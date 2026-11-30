{
  config,
  hostName,
  hostIndex,
  hostIP,
  home-vpn-prefix,
  lib,
  node-vpn-prefix,
  pkgs,
  role,
  ...
}:
let
  # Denotes the "master" node, where the initial clusterInit happens
  is-master = hostIndex == "100";
  node-ip = "${node-vpn-prefix}.${hostIndex}";
  # Contents of /charts in the rke2-runtime image
  bundledCharts = [
    "harvester-cloud-provider"
    "harvester-csi-driver"
    "rancher-vsphere-cpi"
    "rancher-vsphere-csi"
    "rke2-calico"
    "rke2-calico-crd"
    "rke2-canal"
    "rke2-cilium"
    "rke2-coredns"
    "rke2-flannel"
    "rke2-ingress-nginx"
    "rke2-metrics-server"
    "rke2-multus"
    "rke2-runtimeclasses"
    "rke2-snapshot-controller"
    "rke2-snapshot-controller-crd"
    "rke2-snapshot-validation-webhook"
    "rke2-traefik"
    "rke2-traefik-crd"
  ];
in
{
  environment.etc."rancher/rke2/config.yaml".text = builtins.toJSON (
    {
      node-name = config.networking.hostName;
      node-taint = config.setup.taints;
      node-label = [
        "provider=${config.setup.provider}"
        "topology.kubernetes.io/zone=${config.setup.provider}"
      ];

      node-external-ip = hostIP;

      resolv-conf = "/etc/rancher/rke2/resolv.conf";
    }
    // (
      if role == "server" then
        {
          cni = "none";
          disable-kube-proxy = true; # Calico handles it in eBPF mode

          advertise-address = node-ip;
          service-node-port-range = "25000-32767";

          etcd-snapshot-compress = true;
          etcd-snapshot-schedule-cron = "0 */12 * * *";
          etcd-snapshot-retention = 20; # 10 days worth of snapshots
          # Also serve etcd metrics on the node IP (:2381) so vmagent can scrape them;
          # by default they only listen on loopback.
          etcd-expose-metrics = true;

          kube-apiserver-arg = [
            # Faster (was 300) dead node pod rescheduling
            "--default-not-ready-toleration-seconds=30"
            "--default-unreachable-toleration-seconds=30"

            # Production Woodpecker CEL mutation is disabled by default in Kubernetes 1.35
            "--feature-gates=MutatingAdmissionPolicy=true"
            "--runtime-config=admissionregistration.k8s.io/v1beta1=true"

            # Per-resource histograms that no bundled rule or dashboard reads. With ~160 resource types
            # they made up ~40% of /metrics and pushed fra0/fra1 past vmagent's 16MiB scrape limit
            "--disabled-metrics=etcd_request_duration_seconds,apiserver_request_body_size_bytes,apiserver_watch_list_duration_seconds,apiserver_watch_cache_read_wait_seconds,apiserver_response_sizes,apiserver_watch_events_sizes"
          ];

          enable-servicelb = false;
          # TODO: Check if rke2-ingress-nginx is better
          disable = [ "rke2-ingress-nginx" ];

          tls-san = [
            "127.0.0.1"
            "${home-vpn-prefix}.${hostIndex}"
            node-ip
            config.networking.fqdn
            "kube.vpn.${config.networking.domain}"
            "rke2-registration.${config.networking.domain}"
            "${hostName}.ts.${config.networking.domain}"
          ];

          # TODO: Available in next update v1.31.8+rke2r1:
          # secrets-encryption-provider = "aescbc";

          # protect-kernel-defaults = true;
        }
      else
        { }
    )
  );

  systemd = {
    services."rke2-${role}".restartTriggers = [
      config.environment.etc."rancher/rke2/config.yaml".source
    ];

    tmpfiles = {
      # Extra manifests to configure rke2 plugins
      settings."10-rke2-config" =
        if is-master then
          (
            let
              rke2-coredns-config = pkgs.writeTextFile {
                name = "rke2-coredns-config";
                text = builtins.readFile ./rke2-coredns-config.yaml;
              };
            in
            {
              "/var/lib/rancher/rke2/server/manifests/rke2-coredns-config.yaml".C.argument =
                toString rke2-coredns-config;
            }
          )
        else
          { };

      # Mixed-arch servers write differently gzipped chartContent for the bundled charts
      # (per-arch rke2-runtime builds), so their deploy controllers keep overwriting each
      # other's HelmCharts and helm-install jobs rerun forever. Only the master applies them.
      settings."10-rke2-skip-bundled-charts" =
        if role == "server" && !is-master then
          lib.genAttrs' bundledCharts (
            chart: lib.nameValuePair "/var/lib/rancher/rke2/server/manifests/${chart}.yaml.skip" { f = { }; }
          )
        else
          { };

      # Graceful shutdown
      settings."10-rke2-kubelet-config" =
        let
          rke2-kubelet-config = pkgs.writeTextFile {
            name = "rke2-kubelet-config";
            text = ''
              apiVersion: kubelet.config.k8s.io/v1beta1
              kind: KubeletConfiguration
              shutdownGracePeriod: 15m
              shutdownGracePeriodCriticalPods: 5m
            '';
          };
        in
        {
          "/var/lib/rancher/rke2/agent/etc/kubelet.conf.d/10-rke2-kubelet-config.yaml".C.argument =
            toString rke2-kubelet-config;
        };
    };
  };

  # Allow enough time for graceful shutdown
  services.logind.settings.Login.InhibitDelayMaxSec = toString (15 * 60);

  # LVM volumes discovery
  services.udev.packages = with pkgs; [ lvm2 ];
  boot.initrd.services.udev.packages = with pkgs; [ lvm2 ];

  # LINSTOR satellite container mounts /etc/lvm but can't follow NixOS symlinks
  # to /nix/store. Without a readable lvm.conf, it disables udev_sync which
  # breaks /dev/<vgname>/<lvname> symlink creation.
  # Creating a real file here allows the satellite to detect LVM is installed.
  environment.etc."lvm/lvm.conf" = {
    mode = "0644";
    text = ''
      # Minimal LVM config for LINSTOR satellite detection
      # The satellite will merge this with its own settings
      config {
        checks = 1
      }
      activation {
        udev_sync = 1
        udev_rules = 1
      }
    '';
  };

  # Resolve forgejo to traefik-vpn service
  networking.hosts."10.43.0.50" = [
    "git.vpn.${config.networking.domain}"
  ];
}
