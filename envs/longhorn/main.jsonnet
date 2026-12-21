local externalSecrets = import 'external-secrets.libsonnet';
local tk = import 'github.com/grafana/jsonnet-libs/tanka-util/main.libsonnet';
local ingress = import 'helpers/ingress.libsonnet';
local timezone = import 'helpers/timezone.libsonnet';
local k = import 'k.libsonnet';
local metricsFilter = import 'metrics-filter.libsonnet';
local externalSecret = externalSecrets.nogroup.v1.externalSecret;

local helm = tk.helm.new(std.thisFile);

{
  namespace: k.core.v1.namespace.new('longhorn-system'),

  // longhorn-manager exports ~2300 series per node. Keep only what the Longhorn
  // dashboards actually read.
  longhorn: metricsFilter.allowList(helm.template('longhorn', '../../charts/longhorn', {
    namespace: $.namespace.metadata.name,
    values: {
      networkPolicies: {
        enabled: true,
        type: 'rke2',
      },

      persistence: {
        defaultClass: false,
        reclaimPolicy: 'Retain',
        defaultClassReplicaCount: 2,
        defaultDataLocality: 'best-effort',
        // Maybe disable on weak nodes? https://longhorn.io/docs/1.11.0/v2-data-engine/features/selective-v2-data-engine-activation/
        dataEngine: 'v2',

        // V1-only setting; must use the data-engine JSON form or Longhorn rejects it.
        // Keep the counter ON for v1 volumes so auto-salvage can pick the best replica.
        disableRevisionCounter: '{"v1":"false"}',
      },
      // The longhorn bucket must exist under rclone's hetzner-longhorn-crypt: remote before the first backup
      defaultBackupStore: {
        backupTarget: 's3://longhorn@us-east-1/',
        backupTargetCredentialSecret: 'rclone-s3',
      },
      longhornUI: { replicas: 1 },
      ingress: ingress.hostString('storage.vpn.dzerv.art', {
        'traefik.ingress.kubernetes.io/router.middlewares': 'traefik-magicentry@kubernetescrd',
      }),

      service: {
        ui: {
          labels: { 'magicentry.rs/enable': 'true' },
          annotations: {
            'magicentry.rs/name': 'LongHorn',
            'magicentry.rs/url': 'https://storage.vpn.dzerv.art',
            'magicentry.rs/realms': 'admin',
            'magicentry.rs/auth_url_origins': 'https://storage.vpn.dzerv.art',
          },
        },
      },

      defaultSettings: {
        // v2DataEngine: true,
        defaultDataPath: '/dev/mapper/mainpool-longhorn',
        defaultDataLocality: 'best-effort',
        csiAllowedTopologyKeys: 'topology.kubernetes.io/zone',
        nodeDownPodDeletionPolicy: 'delete-both-statefulset-and-deployment-pod',
        // Maybe interrupt mode at some point (needs iommu): https://longhorn.io/docs/1.11.0/v2-data-engine/features/interrupt-mode/

        // SPDK reactor cores for the v2 engine. Longhorn 1.12 ships 0x3 (2 cores)
        // as the default, but settings persist across upgrades, so this cluster was
        // still running the 1.11-era 0x1 (1 core).
        //
        // With a single core, one SPDK reactor serves BOTH I/O polling and
        // management RPCs. Heavy I/O then starves teardown RPCs -- we observed
        // `nvmf_get_subsystems` timing out after 60s in a loop, which leaves the
        // engine stuck (desireState=stopped / currentState=running) and wedges
        // every v2 volume on that node. 2+ cores put I/O and management on
        // separate reactors.
        //
        // Refs: upstream longhorn#13237, INCIDENT-2026-06-2x, INCIDENT-2026-08-07.
        // NOTE: docs say the mask should not exceed the guaranteed CPU for the v2
        // instance-manager (guaranteedInstanceManagerCPU, a % of node allocatable,
        // capped at 40). At the default 12% that is 960m on gr0 / 720m on srv0 /
        // 480m on fra*, i.e. below the 2 cores this mask implies. See the CPU
        // sizing note before raising it -- 4-core nodes cannot reach 2 cores
        // globally and would need a per-node instanceManagerCPURequest override.
        // dataEngineCPUMask: '{"v2":"0x3"}', // can't change after initial deployment

        // Disabled: on this cluster's flaky nodes it auto-attaches detached degraded
        // volumes to rebuild, causing attach/detach flapping during recovery
        // (see INCIDENT-2026-06-23-v2-stuck-detach-reactor-churn.md).
        offlineReplicaRebuilding: false,
        // Disabled: rebuild churn amplifier on flaky nodes / v2 — repeatedly implicated
        // as making incidents worse (see both INCIDENT-2026-06-2x reports). 'true' is
        // also an invalid value; valid options are disabled/least-effort/best-effort.
        replicaAutoBalance: 'disabled',

        orphanResourceAutoDeletion: 'replica-data;instance',
        orphanResourceAutoDeletionGracePeriod: 3 * 24 * 60 * 60,
      },

      metrics: { serviceMonitor: { enabled: true } },
    },
  }), 'up|scrape_samples_scraped|longhorn_volume_actual_size_bytes|longhorn_volume_capacity_bytes|longhorn_volume_robustness|longhorn_volume_state|longhorn_volume_read_throughput|longhorn_volume_write_throughput|longhorn_node_status|longhorn_node_count_total|longhorn_node_storage_capacity_bytes|longhorn_node_storage_usage_bytes|longhorn_node_storage_reservation_bytes|longhorn_disk_capacity_bytes|longhorn_disk_usage_bytes|longhorn_disk_reservation_bytes|longhorn_instance_manager_cpu_usage_millicpu|longhorn_instance_manager_memory_usage_bytes'),

  backupCredentials:
    externalSecret.new('rclone-s3')
    + externalSecret.metadata.withNamespace($.namespace.metadata.name)
    + externalSecret.spec.secretStoreRef.withKind('ClusterSecretStore')
    + externalSecret.spec.secretStoreRef.withName('1password')
    + externalSecret.spec.withDataFrom([{ extract: { key: 'rclone' } }])
    + externalSecret.spec.target.template.withMergePolicy('Replace')
    + externalSecret.spec.target.template.withData({
      AWS_ACCESS_KEY_ID: 'longhorn',
      AWS_SECRET_ACCESS_KEY: '{{ index . "s3-longhorn-pass" }}',
      AWS_ENDPOINTS: 'http://rclone-rc.rclone.svc.cluster.local:9000',
      VIRTUAL_HOSTED_STYLE: 'false',
    }),

  // Extra StorageClasses. Both pinned to the v1 data engine on purpose: the v2
  // (SPDK) engine has repeatedly wedged this cluster's flaky nodes (one SPDK
  // process per node => a single stuck teardown starves all storage on it).
  // See INCIDENT-2026-06-2x reports. RWX is NOT v2-only — it rides on an NFSv4
  // share-manager pod over a regular v1/v2 volume, so v1 RWX works fine here.
  storageClassV1:
    k.storage.v1.storageClass.new('longhorn-v1')
    + k.storage.v1.storageClass.metadata.withAnnotations({
      'storageclass.kubernetes.io/is-default-class': 'true',
    })
    + k.storage.v1.storageClass.withProvisioner('driver.longhorn.io')
    + k.storage.v1.storageClass.withReclaimPolicy('Retain')
    + k.storage.v1.storageClass.withAllowVolumeExpansion(true)
    // Requires Longhorn 1.13+. Recreate this immutable class after upgrading;
    // existing volumes keep their placement. grnet has only one storage node
    + k.storage.v1.storageClass.withVolumeBindingMode('WaitForFirstConsumer')
    + k.storage.v1.storageClass.withAllowedTopologies([
      {
        matchLabelExpressions: [{
          key: 'topology.kubernetes.io/zone',
          values: ['homelab', 'oracle'],
        }],
      },
    ])
    + k.storage.v1.storageClass.withParameters({
      dataEngine: 'v1',
      numberOfReplicas: '2',
      volumeTopology: 'zonal',
      replicaZoneSoftAntiAffinity: 'enabled',
      replicaSoftAntiAffinity: 'disabled',
      staleReplicaTimeout: '30',
      dataLocality: 'best-effort',
      disableRevisionCounter: 'false',
      fsType: 'ext4',
    }),

  // Throwaway: v1, 1 replica, Delete (no Retain), RWX-capable. For ephemeral
  // scratch like woodpecker agent pods. Single replica = no rebuild churn;
  // losing it is fine. PVCs choose RWO or RWX per claim (accessModes), not here.
  storageClassThrowaway:
    k.storage.v1.storageClass.new('longhorn-throwaway')
    + k.storage.v1.storageClass.withProvisioner('driver.longhorn.io')
    + k.storage.v1.storageClass.withReclaimPolicy('Delete')
    + k.storage.v1.storageClass.withAllowVolumeExpansion(true)
    + k.storage.v1.storageClass.withVolumeBindingMode('Immediate')
    + k.storage.v1.storageClass.withParameters({
      dataEngine: 'v1',
      numberOfReplicas: '1',
      staleReplicaTimeout: '30',
      dataLocality: 'best-effort',
      disableRevisionCounter: 'true',
      fromBackup: '',
      fsType: 'ext4',
    }),
}

// v1 migration:
// mkfs.ext4 -m 0 -F -L longhorn-v1 /dev/mapper/mainpool-longhorn
// mkdir -p /var/lib/longhorn-mainpool
// mount /dev/mapper/mainpool-longhorn /var/lib/longhorn-mainpool
