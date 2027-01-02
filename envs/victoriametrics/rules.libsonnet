local common = import './common.libsonnet';
local vm = import 'victoria-metrics-operator.libsonnet';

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
    }, {
      // llm0's llama-swap, through llamaswap-exporter (nixos/inference/telemetry.nix). Both ratios are over all
      // models together: the exporter doesn't split cache or draft counts per model
      name: 'llm0',
      rules: [{
        // llm0 pushes telemetry from its own vmagent. up == 0 catches scrape failures,
        // while absent() catches a host/vmagent stall that stops samples entirely
        alert: 'Llm0Unavailable',
        expr: |||
          (
            up{instance="llm0",job="llama-swap"} == 0
            or absent(up{instance="llm0",job="llama-swap"})
            or absent(up{instance="llm0",job="node-exporter"})
          )
        |||,
        'for': '30m',
        labels: { severity: 'critical' },
        annotations: {
          summary: 'llm0 is unavailable or its telemetry is stale',
          description: 'llm0 inference or node telemetry has been unavailable for 30m. https://grafana.vpn.dzerv.art/d/llm0/llm0',
        },
      }, {
        // A new session's first prompt is all uncached, but agent sessions resend the whole context every
        // turn, so over 3h of real use the cached share stays high even with a few fresh starts. Weighted by
        // tokens and only past 2M prompt tokens (~7 turns of a 280K context), so a burst of new or short
        // sessions doesn't fire it
        alert: 'Llm0PromptCacheHitsLow',
        expr: |||
          (
            increase(llamaswap_total_cache_tokens{instance="llm0"}[3h])
              / increase(llamaswap_total_input_tokens{instance="llm0"}[3h])
          ) < 0.5
          and increase(llamaswap_total_input_tokens{instance="llm0"}[3h]) > 2e6
        |||,
        'for': '30m',
        labels: { severity: 'warning' },
        annotations: {
          summary: 'llm0 prompt cache hits are low',
          description: 'Only {{ $value | humanizePercentage }} of the prompt tokens llm0 processed in the last 3h came from the prompt cache, so long sessions are being re-read from scratch. https://grafana.vpn.dzerv.art/d/llm0/llm0',
        },
      }, {
        // Per model so another engine's drafts cannot hide a regression. The model-labelled
        // counters appear on first use; increase_pure includes their first sample.
        alert: 'Llm0DraftAcceptanceLow',
        expr: |||
          (
            increase_pure(llamaswap_request_draft_accepted_tokens_total{instance="llm0",model!=""}[1h])
              / increase_pure(llamaswap_request_draft_tokens_total{instance="llm0",model!=""}[1h])
          ) < 0.1
          and increase_pure(llamaswap_request_draft_tokens_total{instance="llm0",model!=""}[1h]) > 2000
        |||,
        'for': '30m',
        labels: { severity: 'warning' },
        annotations: {
          summary: 'llm0 speculative draft acceptance is low for {{ $labels.model }}',
          description: 'Only {{ $value | humanizePercentage }} of verified draft tokens for {{ $labels.model }} were accepted in the last hour. https://grafana.vpn.dzerv.art/d/llm0/llm0',
        },
      }],
    }]),
}
