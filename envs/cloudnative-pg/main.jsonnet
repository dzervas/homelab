local tk = import 'github.com/grafana/jsonnet-libs/tanka-util/main.libsonnet';
local affinity = import 'helpers/affinity.libsonnet';
local k = import 'k.libsonnet';
local vm = import 'victoria-metrics-operator.libsonnet';
local helm = tk.helm.new(std.thisFile);

local vmRule = vm.operator.v1beta1.vmRule;

local metricsFilter = import 'metrics-filter.libsonnet';
local shared = import './shared.libsonnet';

local namespace = 'cnpg-system';

{
  namespace: k.core.v1.namespace.new(namespace),

  // The operator's PodMonitor is mostly controller-runtime/Go internals.
  cloudnativePg:
    metricsFilter.allowList(helm.template('cloudnative-pg', '../../charts/cloudnative-pg', {
      namespace: namespace,
      values: {
        fullnameOverride: 'cloudnative-pg',
        replicaCount: 2,
        affinity: affinity.avoidHomelab,
        resources: {
          requests: { cpu: '100m', memory: '100Mi' },
          limits: { memory: '256Mi' },
        },
        monitoring: {
          podMonitorEnabled: true,
          grafanaDashboard: { create: true },
        },
      },
    }), 'up|scrape_samples_scraped|cnpg_.*'),

  alerts:
    vmRule.new('cnpg')
    + vmRule.metadata.withNamespace(namespace)
    + vmRule.spec.withGroups([{
      name: 'cnpg',
      rules: [{
        alert: 'CNPGReplicationBroken',
        // An inactive physical slot can have no WAL-distance sample; match either condition independently
        expr: |||
          max by (namespace, job, pod, slot_name) (
            (cnpg_pg_replication_slots_active{slot_type="physical"} == 0)
            or (cnpg_pg_replication_slots_pg_wal_lsn_diff{slot_type="physical"} > 1073741824)
          ) and on (namespace, job, pod) (cnpg_pg_replication_in_recovery == 0)
        |||,
        'for': '15m',
        // The primary still serves; KubePersistentVolumeFillingUp goes critical if its WAL fills the volume
        labels: { severity: 'warning' },
        annotations: {
          summary: 'CNPG {{ $labels.job }}: replica slot {{ $labels.slot_name }} on primary {{ $labels.pod }} is inactive or retaining too much WAL',
          description: "The primary's physical replication slot for a replica is inactive (replica not streaming) and/or retains more than 1 GiB of WAL (replica far behind). Retained WAL grows until max_slot_wal_keep_size invalidates the slot (replica then needs `kubectl cnpg destroy <cluster> <n>` to re-clone) or the primary's volume fills. Check `kubectl cnpg status` and the replica's logs.",
        },
      }],
    }]),
} + shared
