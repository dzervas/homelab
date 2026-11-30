local common = import './common.libsonnet';
local vm = import 'victoria-metrics-operator-libsonnet/0.63/main.libsonnet';

local vmRule = vm.operator.v1beta1.vmRule;

{
  customAlerts:
    vmRule.new('custom')
    + vmRule.metadata.withNamespace(common.namespace)
    + vmRule.spec.withGroups([{
      name: 'custom',
      rules: [{
        // Replaces the bundled rule (disabled in main.jsonnet's defaultRules). Upstream's 150ms is below
        // the gr0<->fra RTT: the p99 sits at ~200ms (histogram buckets 102.4ms/204.8ms/409.6ms), while
        // fra0<->fra1 is ~25ms
        alert: 'etcdMemberCommunicationSlow',
        expr: 'histogram_quantile(0.99, rate(etcd_network_peer_round_trip_time_seconds_bucket{job="kube-etcd"}[5m])) > 0.25',
        'for': '10m',
        labels: { severity: 'warning' },
        annotations: {
          summary: 'etcd cluster member communication is slow.',
          description: 'etcd member communication with {{ $labels.To }} is taking {{ $value }}s on etcd instance {{ $labels.instance }}.',
        },
      }, {
        // Replaces the bundled rule (disabled in main.jsonnet's defaultRules), which joins on the
        // node-exporter pod; the NixOS exporters (nodeExporterScrape) have none
        record: 'node:node_num_cpu:sum',
        expr: 'count by (node) (node_cpu_seconds_total{job="node-exporter", mode="idle"})',
      }, {
        // HexToaster is deployed outside this repo; UptimeRobot covers its external availability
        alert: 'HexToasterBackendErrors',
        // Baseline is zero 5xx over 24h, so any occurrence is an app-level failure
        expr: 'sum(increase(traefik_service_requests_total{exported_service="hextoaster-hextoaster-3000@kubernetes", code=~"5.."}[15m])) > 0',
        labels: { severity: 'critical', namespace: 'hextoaster' },
        annotations: {
          summary: 'HexToaster backend errors detected',
          description: 'HexToaster backend returned {{ $value | humanize }} 5xx responses in the last 15 minutes, even if the pod and ingress are healthy.',
        },
      }, {
        // wg0 is the NixOS node mesh (nixos/), not envs/wireguard
        alert: 'WireGuardPacketLoss',
        expr: 'sum by (instance) (rate(node_network_transmit_drop_total{job="node-exporter", device="wg0"}[5m])) > 1',
        'for': '10m',
        labels: { severity: 'warning' },
        annotations: {
          summary: 'wg0 transmit drops on {{ $labels.instance }}',
          description: 'Node {{ $labels.instance }} is dropping {{ $value | humanize }} packets/s on wg0 for over 10 minutes.',
        },
      }],
    }]),
}
