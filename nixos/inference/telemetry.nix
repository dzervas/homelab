# Pushes llm0's metrics and journal into the cluster's VictoriaMetrics/VictoriaLogs. llm0 is outside the
# cluster and the pods only reach the LAN through a single egress gateway node (envs/traefik/llm0.libsonnet),
# so llm0 sends instead of being scraped: telemetry.dzerv.art resolves to every internet-facing node, and
# any of their Traefiks will do (envs/victoriametrics/main.jsonnet).
#
# Both authenticate with the client-llm0 certificate (envs/cert-manager/pki.libsonnet), copied by hand
# from its cert-manager secret (tls.crt/tls.key) to clientCert/clientKey, root-only. The services read
# them as systemd credentials, since both run as DynamicUsers.
#
# systemd-journal-upload sends the whole journal on its first start (no cursor saved yet). To start from
# now instead, before the first deploy:
#   install -d -m 0700 /var/lib/private && mkdir -p /var/lib/private/systemd/journal-upload
#   echo "LAST_CURSOR=$(journalctl -n1 -o export | sed -n 's/^__CURSOR=//p')" > /var/lib/private/systemd/journal-upload/state
{
  config,
  lib,
  pkgs,
  ...
}: let
  telemetryUrl = "https://telemetry.dzerv.art";
  clientCert = "/var/lib/telemetry/client.crt";
  clientKey = "/var/lib/telemetry/client.key";
  credentials = [
    "client.crt:${clientCert}"
    "client.key:${clientKey}"
  ];
  exporters = config.services.prometheus.exporters;
  hostDisks = lib.mapAttrsToList (_: disk: disk.device) config.disko.devices.disk;
  llamaswapExporterPort = 9105;

  # Same job/instance/node labels as the cluster nodes' scrapes, so the bundled node-exporter
  # dashboards and rules pick llm0 up
  localScrape = job: port: {
    job_name = job;
    static_configs = [{
      targets = [ "127.0.0.1:${toString port}" ];
      labels = {
        instance = config.networking.hostName;
        node = config.networking.hostName;
      };
    }];
  };
in {
  services = {
    prometheus.exporters = {
      node = {
        enable = true;
        listenAddress = "127.0.0.1";
        # amdgpu busy %, VRAM and GTT use (the model weights live in GTT on this APU)
        enabledCollectors = [ "drm" ];
      };
      smartctl = {
        enable = true;
        listenAddress = "127.0.0.1";
        devices = hostDisks;
      };
    };

    vmagent = {
      enable = true;
      remoteWrite.url = "${telemetryUrl}/api/v1/write";
      extraArgs = [
        "-remoteWrite.tlsCertFile=%d/client.crt"
        "-remoteWrite.tlsKeyFile=%d/client.key"
      ];
      prometheusConfig = {
        # As envs/victoriametrics' VMNodeScrapes
        scrape_configs = [
          (localScrape "node-exporter" exporters.node.port // { scrape_interval = "30s"; })
          (localScrape "smartctl" exporters.smartctl.port // { scrape_interval = "1m"; })
          (localScrape "llama-swap" llamaswapExporterPort // { scrape_interval = "30s"; })
        ];
      };
    };

    journald.upload = {
      enable = true;
      settings.Upload = {
        # systemd-journal-upload appends /upload. The explicit port matters: with no ':' after the scheme it
        # appends its default ":19532" to the end of the URL, path included (setup_uploader in journal-upload.c)
        URL = "${telemetryUrl}:443/insert/journald";
        ServerKeyFile = "/run/credentials/systemd-journal-upload.service/client.key";
        ServerCertificateFile = "/run/credentials/systemd-journal-upload.service/client.crt";
        # Traefik serves the Let's Encrypt certificate
        TrustedCertificateFile = "/etc/ssl/certs/ca-certificates.crt";
        # VictoriaLogs answers with Accept-Encoding: zstd (app/vlinsert/journald)
        Compression = "zstd";
      };
    };
  };

  systemd.services = {
    # Per-request speeds and token counts from llama-swap's activity API (overlays/llamaswap-exporter.nix).
    # It only reads timings and token counts: request/response captures are off (captureBuffer: 0)
    llamaswap-exporter = {
      description = "Prometheus exporter for llama-swap's request metrics";
      after = [ "llama-swap.service" ];
      wantedBy = [ "multi-user.target" ];
      environment = {
        LLAMASWAP_URL = "http://127.0.0.1:8080"; # llama-swap.nix
        EXPORTER_LISTEN = "127.0.0.1";
        EXPORTER_PORT = toString llamaswapExporterPort;
        # A handful of models, so the per-model split stays small
        HISTOGRAM_MODEL_LABEL = "1";
        # Read native DSpark counters from already-loaded engines without routing inference requests.
        MAYA_DRAFT_METRICS = "1";
      };
      serviceConfig = {
        ExecStart = lib.getExe pkgs.llamaswap-exporter;
        Restart = "on-failure";
        DynamicUser = true;
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
        ];
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectHome = true;
        PrivateDevices = true;
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
        ];
      };
    };

    vmagent.serviceConfig.LoadCredential = credentials;
    systemd-journal-upload.serviceConfig.LoadCredential = credentials;
  };
}
