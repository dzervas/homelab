local common = import './common.libsonnet';
local vm = import 'victoria-metrics-operator.libsonnet';

local vmRule = vm.operator.v1beta1.vmRule;

// The chart bundles vmanomaly v1.32.0, which still verifies license keys; -eula needs >= v1.33.0
local version = 'v1.33.1';

// Daily-seasonal model shared by both readers: homelab load follows the clock, not the week.
// Online, so it keeps learning between the bootstrap fits; anomaly_score > 1 is anomalous
local anomaly(name, reader, queries) = {
  apiVersion: 'operator.victoriametrics.com/v1',
  kind: 'VMAnomaly',
  metadata: { name: name, namespace: common.namespace },
  spec: common.enterprise(version) {
    startupProbe: {
      httpGet: { path: '/health', port: 'monitoring-http' },
      periodSeconds: 10,
      timeoutSeconds: 5,
      failureThreshold: 60,
    },
    reader: { samplingPeriod: '5m' } + reader,
    writer: {
      datasourceURL: common.vmsingleUrl,
      metricFormat: { __name__: '$VAR', 'for': '$QUERY_KEY', extraLabels: { anomaly_detector: name } },
    },
    configRawYaml: std.manifestYamlDoc({
      reader: { queries: queries },
      schedulers: {
        periodic: { class: 'periodic', infer_every: '5m', fit_every: '1000w', fit_window: '14d' },
      },
      models: {
        daily: {
          class: 'quantile_online',
          // The operator parses these as lists before handing the config to vmanomaly
          queries: std.objectFields(queries),
          schedulers: ['periodic'],
          seasonal_interval: '1d',
          min_subseason: '1h',
          quantiles: [0.25, 0.5, 0.75],
          iqr_threshold: 2.0,
          decay: 0.99,
          // One day of 5m samples before scoring
          min_n_samples_seen: 288,
          clip_predictions: true,
        },
      },
    }),
  },
};

{
  metricsAnomaly: anomaly('metrics', { datasourceURL: common.vmsingleUrl }, {
    node_cpu: {
      expr: '1 - avg by (node) (rate(node_cpu_seconds_total{job="node-exporter", mode="idle"}[5m]))',
      step: '5m',
      data_range: [0, 1],
      detection_direction: 'above_expected',
      min_dev_from_expected: [0, 0.1],
    },
    node_memory: {
      expr: '1 - node_memory_MemAvailable_bytes{job="node-exporter"} / node_memory_MemTotal_bytes{job="node-exporter"}',
      step: '5m',
      data_range: [0, 1],
      detection_direction: 'above_expected',
      min_dev_from_expected: [0, 0.05],
    },
    node_disk_busy: {
      expr: 'max by (node) (rate(node_disk_io_time_seconds_total{job="node-exporter"}[5m]))',
      step: '5m',
      data_range: [0, 1],
      detection_direction: 'above_expected',
      min_dev_from_expected: [0, 0.1],
    },
    http_requests: {
      expr: 'sum by (exported_service) (rate(traefik_service_requests_total[5m]))',
      step: '5m',
      data_range: [0, 'inf'],
      detection_direction: 'both',
      // Most services are low-traffic, so require both a large relative and a minimal absolute change
      min_rel_dev_from_expected: [50, 100],
      min_dev_from_expected: [0.05, 0.05],
    },
    http_5xx: {
      expr: 'sum by (exported_service) (rate(traefik_service_requests_total{code=~"5.."}[5m]))',
      step: '5m',
      data_range: [0, 'inf'],
      detection_direction: 'above_expected',
      // ~3 errors per 5 minutes
      min_dev_from_expected: [0, 0.01],
    },
  }),

  logsAnomaly: anomaly('logs', { class: 'vlogs', datasourceURL: common.vlsingleUrl }, {
    log_rate: {
      expr: '* | stats by (kubernetes.pod_namespace) rate() as logs_per_sec',
      step: '5m',
      data_range: [0, 'inf'],
      detection_direction: 'above_expected',
      min_rel_dev_from_expected: [0, 100],
      min_dev_from_expected: [0, 0.5],
    },
    error_log_rate: {
      expr: 'level:~"(?i)^(error|err|fatal|panic|crit|critical)$" | stats by (kubernetes.pod_namespace) rate() as errors_per_sec',
      step: '5m',
      data_range: [0, 'inf'],
      detection_direction: 'above_expected',
      // ~30 error lines per 5 minutes
      min_dev_from_expected: [0, 0.1],
    },
  }),

  anomalyAlerts:
    vmRule.new('anomaly')
    + vmRule.metadata.withNamespace(common.namespace)
    + vmRule.spec.withGroups([{
      name: 'anomaly',
      rules: [{
        // info until the models have proven themselves
        alert: 'AnomalyDetected',
        expr: 'anomaly_score > 1',
        'for': '15m',
        labels: { severity: 'info' },
        annotations: {
          summary: '{{ $labels.anomaly_detector }} anomaly in {{ $labels.for }}',
          description: 'vmanomaly flagged {{ $labels.for }} ({{ $labels.node }}{{ $labels.exported_service }}{{ index $labels "kubernetes.pod_namespace" }}) as anomalous for 15 minutes (score {{ $value | humanize }}).',
        },
      }],
    }]),
}
