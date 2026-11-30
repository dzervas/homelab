local tk = import 'github.com/grafana/jsonnet-libs/tanka-util/main.libsonnet';
local ingress = import 'helpers/ingress.libsonnet';
local k = import 'k.libsonnet';
local vm = import 'victoria-metrics-operator-libsonnet/0.63/main.libsonnet';

local networkPolicy = k.networking.v1.networkPolicy;
local vmNodeScrape = vm.operator.v1beta1.vmNodeScrape;
local helm = tk.helm.new(std.thisFile);

local namespace = 'victoriametrics';
local versions = std.parseYaml(importstr '../../charts/victoria-metrics-k8s-stack/values.yaml').global.versions;

// Since v1.156 enterprise components only need the ESA accepted (-eula), no license key
// The chart only appends -enterprise to the tag when a (deprecated) license key is set
local enterprise(version) = {
  image: { tag: version + '-enterprise' },
  license: { acceptEULA: true },
};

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
          extraArgs: { 'opentelemetry.usePrometheusNaming': 'true' },
          retentionPeriod: '1y',  // 8W is more than 50Gi
          storage: { storageClassName: 'longhorn-throwaway', resources: { requests: { storage: '50Gi' } } },
          nodeSelector: { provider: 'oracle' },
        },
        ingress: ingress.hostList('metrics.vpn.dzerv.art'),
      },
      vmagent: { spec: enterprise(versions.metrics) },
      vmalert: { spec: enterprise(versions.metrics) },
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

  smartctlExporterScrape:
    nodeScrape('nixos-smartctl-exporter', '9633', 'smartctl')
    + vmNodeScrape.spec.withInterval('1m'),
}
