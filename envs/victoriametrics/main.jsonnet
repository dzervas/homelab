local anomaly = import './anomaly.libsonnet';
local common = import './common.libsonnet';
local rules = import './rules.libsonnet';
local externalSecrets = import 'external-secrets.libsonnet';
local tk = import 'github.com/grafana/jsonnet-libs/tanka-util/main.libsonnet';
local ingress = import 'helpers/ingress.libsonnet';
local k = import 'k.libsonnet';
local vm = import 'victoria-metrics-operator.libsonnet';

local externalSecret = externalSecrets.nogroup.v1.externalSecret;
local ing = k.networking.v1.ingress;
local ingressRule = k.networking.v1.ingressRule;
local httpIngressPath = k.networking.v1.httpIngressPath;
local networkPolicy = k.networking.v1.networkPolicy;
local vmNodeScrape = vm.operator.v1beta1.vmNodeScrape;
local helm = tk.helm.new(std.thisFile);

local namespace = common.namespace;
local enterprise = common.enterprise;
// Shared by envs/ntfy (user alertmanager, publish-only on the alerts topic)
local ntfyAuth = 'ntfy-alertmanager-auth';
local chartDefaults = std.parseYaml(importstr '../../charts/victoria-metrics-k8s-stack/values.yaml');
local versions = chartDefaults.global.versions;
// Push endpoint for machines outside the cluster (llm0: nixos/inference/telemetry.nix)
local telemetryHost = 'telemetry.dzerv.art';

// Grafana itself lives in envs/grafana
local grafanaAccess(name, selector) =
  networkPolicy.new(name)
  + networkPolicy.metadata.withNamespace(namespace)
  + networkPolicy.spec.podSelector.withMatchLabels(selector)
  + networkPolicy.spec.withPolicyTypes(['Ingress'])
  + networkPolicy.spec.withIngress([{
    from: [{
      namespaceSelector: { matchLabels: { 'kubernetes.io/metadata.name': 'grafana' } },
      podSelector: { matchLabels: { 'app.kubernetes.io/name': 'grafana' } },
    }],
  }]);

// NixOS runs the exporters on each node's VPN IP (nixos/rke2/metrics.nix), which is the node InternalIP
local nodeScrape(name, port, job) =
  vmNodeScrape.new(name)
  + vmNodeScrape.metadata.withNamespace(namespace)
  + vmNodeScrape.spec.withPort(port)
  + vmNodeScrape.spec.withPath('/metrics')
  // The bundled node-exporter rules and dashboards select on job
  + vmNodeScrape.spec.withRelabelConfigs([
    { action: 'replace', target_label: 'job', replacement: job },
  ]);

{
  namespace: k.core.v1.namespace.new(namespace),

  victoriametrics: helm.template('victoriametrics', '../../charts/victoria-metrics-k8s-stack', {
    namespace: namespace,
    values: {
      fullnameOverride: 'victoriametrics',

      vmsingle: {
        spec: enterprise(versions.metrics) {
          extraArgs: {
            'opentelemetry.usePrometheusNaming': 'true',
            // The default of 2 repeatedly rejected vmalert evaluations with HTTP 429
            'search.maxConcurrentRequests': '4',
          },
          retentionPeriod: '1y',  // 8W is more than 50Gi
          storage: { storageClassName: 'longhorn-throwaway', resources: { requests: { storage: '50Gi' } } },
          // TODO: Move back to oracle
          // Keep the pod with its only Longhorn replica; cross-provider I/O stalled the Oracle nodes
          nodeSelector: { 'kubernetes.io/hostname': 'gr0' },
        },
        ingress: ingress.hostList('metrics.vpn.dzerv.art'),
      },
      vmagent: {
        spec: enterprise(versions.metrics) {
          // Operator defaults, except the CPU limit: 200m throttled ~27% of periods on gr0
          resources: {
            requests: { cpu: '50m', memory: '200Mi' },
            limits: { cpu: '500m', memory: '500Mi' },
          },
        },
      },
      vmalert: { spec: enterprise(versions.metrics) },

      alertmanager: {
        spec: { secrets: [ntfyAuth] },
        config: {
          route: {
            receiver: 'ntfy',
            // severity keeps each notification single-severity for the ntfy template's priority
            group_by: ['alertgroup', 'alertname', 'severity'],
            group_wait: '30s',
            group_interval: '5m',
            repeat_interval: '1d',
            routes: [
              // Watchdog always fires (dead man's switch) and InfoInhibitor only feeds inhibit_rules
              { matchers: ['severity="none"'], receiver: 'blackhole' },
              // llm0 deliberately uses most of its memory for inference
              { matchers: ['alertname="NodeMemoryHighUtilization"', 'instance="llm0"'], receiver: 'blackhole' },
            ],
          },
          // As in the chart's commented example, minus the cluster label we don't set
          inhibit_rules: [
            {
              source_matchers: ['severity="critical"'],
              target_matchers: ['severity=~"warning|info"'],
              equal: ['namespace', 'alertname'],
            },
            {
              source_matchers: ['severity="warning"'],
              target_matchers: ['severity="info"'],
              equal: ['namespace', 'alertname'],
            },
            {
              source_matchers: ['alertname="InfoInhibitor"'],
              target_matchers: ['severity="info"'],
              equal: ['namespace'],
            },
          ],
          receivers: [
            { name: 'blackhole' },
            {
              name: 'ntfy',
              webhook_configs: [{
                // Formatted by the alertmanager template in envs/ntfy
                // click (URL-encoded): tapping the notification opens
                // https://grafana.vpn.dzerv.art/alerting/groups?alertmanager=Alertmanager
                url: 'http://ntfy.ntfy.svc.cluster.local.:8080/alerts?template=alertmanager&click=https%3A%2F%2Fgrafana.vpn.dzerv.art%2Falerting%2Fgroups%3Falertmanager%3DAlertmanager',
                send_resolved: true,
                max_alerts: 10,
                http_config: {
                  authorization: { credentials_file: '/etc/vm/secrets/%s/token' % ntfyAuth },
                },
              }],
            },
          ],
        },
      },
      // vmalert's datasource proxy, created because logs are enabled
      internal: { vmauth: { spec: enterprise(versions.metrics) } },

      // Replaces the Grafana Cloud Alloy log pipeline
      vlsingle: {
        enabled: true,
        spec: enterprise(versions.logs) {
          retentionPeriod: '1',  // Months
          storage: { storageClassName: 'longhorn-throwaway', resources: { requests: { storage: '20Gi' } } },
          nodeSelector: { provider: 'oracle' },
        },
      },
      vlagent: {
        enabled: true,
        spec: enterprise(versions.logs),
      },

      external: {
        grafana: {
          host: 'grafana.vpn.dzerv.art',
          datasource: 'VictoriaMetrics',
        },
      },
      grafana: {
        enabled: false,
        forceDeployDatasource: true,
        // Not installed here: the chart only emits the plugin datasources when these are listed
        // Keep in sync with envs/grafana
        plugins: ['victoriametrics-metrics-datasource', 'victoriametrics-logs-datasource'],
      },

      // Helm post-install hook that fetches dashboards and rules from upstream. Tanka applies it as
      // a plain Job: it re-syncs on every apply after its TTL, and shows up in tk diff until then
      syncJob: { enabled: true },
      defaultDashboards: {
        sources: {
          // Node exporter comes from NixOS (nodeScrapes below), not the bundled DaemonSet
          'node-exporter-full': { enabled: true },
        },
      },
      defaultRules: {
        sources: {
          'node-exporter': { enabled: true },
        },
        // Overrides match by alert name across all groups, including every severity variant
        rules: {
          // Replaced in rules.libsonnet
          etcdMemberCommunicationSlow: { enabled: false },
          'node:node_num_cpu:sum': { enabled: false },
        } + {
          // Upstream critical, but nothing is down or losing data yet, so warning: resource pressure,
          // predictions, degraded monitoring or an old config still running. None has a warning
          // variant, so this doesn't duplicate alerts. Critical is for outages, data loss and
          // imminent exhaustion (the critical variants of the filling-up alerts)
          [name]: { spec: { labels: { severity: 'warning' } } }
          for name in [
            'TooHighCPUUsage',
            'TooHighMemoryUsage',
            'TooHighGoroutineSchedulingLatency',
            'TooManyRestarts',
            'TooManyTSIDMisses',
            'DiskRunsOutOfSpace',  // 80% used
            'DiskRunsOutOfSpaceIn3Days',
            'SeriesLimitHourReached',  // 90% of the limit
            'SeriesLimitDayReached',
            'etcdGRPCRequestsSlow',
            'KubeStateMetricsListErrors',
            'KubeStateMetricsWatchErrors',
            'KubeStateMetricsShardingMismatch',
            'KubeStateMetricsShardsMissing',
            'AlertmanagerFailedReload',
            'AlertmanagerConfigInconsistent',
            'AlertmanagerMembersInconsistent',
          ]
        },
      },

      // Every host-network pod repeats the short-lived Cilium host links; keep normal pod interfaces
      // The per-endpoint chart override replaces, rather than appends to, the default relabel list
      kubelet: {
        vmScrapes: {
          cadvisor: {
            spec: {
              metricRelabelConfigs: chartDefaults.kubelet.vmScrape.spec.metricRelabelConfigs + [{
                action: 'drop',
                sourceLabels: ['__name__', 'interface'],
                regex: 'container_network_.*;lxc[0-9a-f]{12}',
              }],
            },
          },
        },
      },

      // As the chart's endpoint, plus max_scrape_size: fra0/fra1's /metrics was over vmagent's 16MiB default.
      // nixos/rke2/config.nix now disables the biggest unused histograms; drop this override if
      // scrape_response_size_bytes{job="apiserver"} stays well under 16MiB afterwards
      kubeApiServer: {
        vmScrape: {
          spec: {
            endpoints: [{
              bearerTokenFile: '/var/run/secrets/kubernetes.io/serviceaccount/token',
              port: 'https',
              scheme: 'https',
              tlsConfig: { caFile: '/var/run/secrets/kubernetes.io/serviceaccount/ca.crt', serverName: 'kubernetes' },
              max_scrape_size: '64MiB',
            }],
          },
        },
      },

      // RKE2 serves plain-http etcd metrics on the node IP (etcd-expose-metrics in nixos/rke2/config.nix)
      kubeEtcd: {
        service: { port: 2381, targetPort: 2381 },
        vmScrape: { spec: { endpoints: [{ port: 'http-metrics', scheme: 'http' }] } },
      },
      // TODO: The following listen at pod-localhost by default so we can't scrape them
      // TODO: Scrape RKE2 metrics too: https://docs.rke2.io/reference/metrics
      kubeScheduler: { enabled: false },
      kubeControllerManager: { enabled: false },
      // NixOS defined
      'prometheus-node-exporter': { enabled: false },

      // Deployed below from its own chart
      'victoria-metrics-operator': { enabled: false },
    },
  }),

  // The stack bundles operator v0.75, whose CRDs only accept license.acceptEULA on VMSingle/VMCluster
  // TODO: Fold back into the stack once it bundles operator >= v0.76
  operator: helm.template('victoriametrics', '../../charts/victoria-metrics-operator', {
    namespace: namespace,
    values: {
      // The stack passes these down to its bundled operator as the default component versions
      global: { versions: versions },
      // As in the stack. The templated CRDs (plain: false) come from a stale crd.yaml without acceptEULA
      crds: { plain: true },
      serviceMonitor: { enabled: true },
      admissionWebhooks: {
        // Same as the stack: lets CRs apply in the same pass as the operator
        policy: 'Ignore',
        certManager: { enabled: true },
      },
    },
  }),

  // Prometheus CRDs (needed for ServiceMonitor scraping compatibility)
  prometheusCrds: helm.template('prometheus-crds', '../../charts/prometheus-operator-crds', {
    namespace: namespace,
  }),

  grafanaAccessNetworkPolicy: grafanaAccess('allow-victoriametrics-grafana', {
    'app.kubernetes.io/name': 'vmsingle',
    'app.kubernetes.io/instance': 'victoriametrics',
  }),
  grafanaAccessNetworkPolicyLogs: grafanaAccess('allow-victoriametrics-grafana-logs', {
    'app.kubernetes.io/name': 'vlsingle',
    'app.kubernetes.io/instance': 'victoriametrics',
  }),

  // Public, but Traefik requires a client certificate (any from envs/cert-manager's client-ca), and only
  // the two write endpoints are routed. HTTP/1.1 only, for systemd-journal-upload (envs/traefik/middleware.libsonnet)
  telemetryIngress:
    ing.new('telemetry')
    + ing.metadata.withNamespace(namespace)
    + ing.metadata.withAnnotations(ingress.certAnnotations {
      'traefik.ingress.kubernetes.io/router.tls.options': 'traefik-mtls-http1@kubernetescrd',
    })
    + ing.spec.withIngressClassName('traefik')
    + ing.spec.withRules([
      ingressRule.withHost(telemetryHost)
      + ingressRule.http.withPaths([
        httpIngressPath.withPath('/api/v1/write')
        + httpIngressPath.withPathType('Exact')
        + httpIngressPath.backend.service.withName('vmsingle-victoriametrics')
        + httpIngressPath.backend.service.port.withNumber(8428),
        // systemd-journal-upload
        httpIngressPath.withPath('/insert/journald/upload')
        + httpIngressPath.withPathType('Exact')
        + httpIngressPath.backend.service.withName('vlsingle-victoriametrics')
        + httpIngressPath.backend.service.port.withNumber(9428),
      ]),
    ])
    + ing.spec.withTls([{
      hosts: [telemetryHost],
      secretName: std.strReplace(telemetryHost, '.', '-') + '-cert',
    }]),

  telemetryNetworkPolicy:
    networkPolicy.new('allow-victoriametrics-telemetry')
    + networkPolicy.metadata.withNamespace(namespace)
    + networkPolicy.spec.podSelector.withMatchExpressions([
      { key: 'app.kubernetes.io/name', operator: 'In', values: ['vmsingle', 'vlsingle'] },
    ])
    + networkPolicy.spec.podSelector.withMatchLabels({ 'app.kubernetes.io/instance': 'victoriametrics' })
    + networkPolicy.spec.withPolicyTypes(['Ingress'])
    + networkPolicy.spec.withIngress([{
      from: [{
        namespaceSelector: { matchLabels: { 'kubernetes.io/metadata.name': 'traefik' } },
        podSelector: { matchLabels: { 'app.kubernetes.io/name': 'traefik' } },
      }],
      ports: [{ protocol: 'TCP', port: 8428 }, { protocol: 'TCP', port: 9428 }],
    }]),

  operatorWebhookNetworkPolicy:
    networkPolicy.new('victoriametrics-op-webhook')
    + networkPolicy.metadata.withNamespace(namespace)
    + networkPolicy.spec.podSelector.withMatchLabels({
      'app.kubernetes.io/name': 'victoria-metrics-operator',
      'app.kubernetes.io/instance': 'victoriametrics',
    })
    + networkPolicy.spec.withPolicyTypes(['Ingress'])
    + networkPolicy.spec.withIngress([
      {
        from: [
          { namespaceSelector: {} },
          { podSelector: {} },
          { ipBlock: { cidr: '0.0.0.0/0' } },
        ],
        ports: [{ protocol: 'TCP', port: 9443 }],
      },
    ]),

  ntfyAuth:
    externalSecret.new(ntfyAuth)
    + externalSecret.metadata.withNamespace(namespace)
    + externalSecret.spec.secretStoreRef.withKind('ClusterSecretStore')
    + externalSecret.spec.secretStoreRef.withName(ntfyAuth)
    + externalSecret.spec.withData([{
      secretKey: 'token',
      remoteRef: { key: ntfyAuth, property: 'token' },
    }]),

  nodeExporterScrape:
    nodeScrape('nixos-node-exporter', '9100', 'node-exporter')
    + vmNodeScrape.spec.withInterval('30s')
    + vmNodeScrape.spec.withMetricRelabelConfigs([
      {
        action: 'drop',
        source_labels: ['mountpoint'],
        regex: '/var/lib/kubelet/pods.+',
      },
    ]),

  // vlagent only collects container logs (https://github.com/VictoriaMetrics/VictoriaLogs/issues/968)
  kubernetesEvents: helm.template('kubernetes-events', '../../charts/opentelemetry-collector', {
    namespace: namespace,
    values: {
      mode: 'deployment',
      image: { repository: 'otel/opentelemetry-collector-k8s' },
      presets: { kubernetesEvents: { enabled: true, useK8sEventsReceiver: true } },
      resources: {
        requests: { cpu: '10m', memory: '64Mi' },
        limits: { memory: '256Mi' },
      },
      // Only the events pipeline: drop the chart's default OTLP/Jaeger/Zipkin listeners
      ports: {
        otlp: { enabled: false },
        'otlp-http': { enabled: false },
        'jaeger-compact': { enabled: false },
        'jaeger-thrift': { enabled: false },
        'jaeger-grpc': { enabled: false },
        zipkin: { enabled: false },
      },
      // Nothing listens anymore, and a Service without ports is invalid
      service: { enabled: false },
      config: {
        receivers: { otlp: null, jaeger: null, zipkin: null, prometheus: null },
        exporters: {
          'otlphttp/victorialogs': {
            logs_endpoint: common.vlsingleUrl + '/insert/opentelemetry/v1/logs',
            // Every involved object's uid/resource_version is a resource attribute, which would make a stream each
            headers: { 'VL-Stream-Fields': 'k8s.namespace.name,k8s.object.kind' },
          },
        },
        service: {
          pipelines: {
            logs: { receivers: [], exporters: ['otlphttp/victorialogs'] },
            metrics: null,
            traces: null,
          },
        },
      },
    },
  }),

  smartctlExporterScrape:
    nodeScrape('nixos-smartctl-exporter', '9633', 'smartctl')
    + vmNodeScrape.spec.withInterval('1m')
    // Only nodes with SMART-capable disks run the exporter (nixos/rke2/metrics.nix)
    + vmNodeScrape.spec.selector.withMatchLabels({ 'smartctl-exporter': 'running' }),
} + rules + anomaly
