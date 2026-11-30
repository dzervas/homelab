{
	config,
  lib,
  hostIndex,
  node-vpn-iface,
  node-vpn-prefix,
  ...
}: let
  listenAddress = "${node-vpn-prefix}.${hostIndex}";

  # This host's own disks. Longhorn attaches its iSCSI volumes (IET VIRTUAL-DISK) as sdX too,
  # and the letters are reassigned as pods move, so device names alone can't tell them apart.
  hostDisks = lib.mapAttrsToList (_: disk: disk.device) config.disko.devices.disk;

  # Autodiscovery would include the Longhorn volumes, and the exporter then fails the whole
  # scrape with "unregistered descriptor" errors. smartctl can't read virtio (vdX) or SD/eMMC (mmcblkX).
  smartDevices = lib.filter (d: builtins.match "/dev/(vd|mmcblk).*" d == null) hostDisks;
in {
  services.prometheus.exporters = {
    node = {
      inherit listenAddress;
      enable = true;
      openFirewall = true;
      # Subsystems not present on these nodes; each still emits series by default.
      disabledCollectors = [
        "ipvs"  # Cilium replaces kube-proxy, so there are no IPVS tables
        "infiniband"
        "fibrechannel"
        "tapestats"
        "nfs"
        "nfsd"
        "xfs"
        "selinux"
      ];
      # Kubernetes nodes churn a veth per pod and a mount per container volume,
      # which multiplies the netdev/filesystem collectors into thousands of series.
      extraFlags = [
        "--collector.netdev.device-exclude=^(veth|lxc|cilium|cni|docker|flannel|kube|tap|dummy|virbr).*"
        # netclass is a separate collector with its own filter and ignores nothing by default.
        "--collector.netclass.ignored-devices=^(veth|lxc|cilium|cni|docker|flannel|kube|tap|dummy|virbr).*"
        "--collector.filesystem.mount-points-exclude=^/(dev|proc|sys|run/containerd|var/lib/kubelet|var/lib/rancher|var/lib/longhorn|var/lib/docker)($|/)"
        # Only the host's disks and its LVM devices: each Longhorn attachment would mint new
        # series. Longhorn exports its own longhorn_volume_* metrics for per-volume I/O.
        "--collector.diskstats.device-include=^(${lib.concatMapStringsSep "|" baseNameOf hostDisks}|dm-[0-9]+)$"
      ];
      firewallRules = ''iifname ${node-vpn-iface} tcp dport ${toString config.services.prometheus.exporters.node.port} counter accept'';
    };
    smartctl = {
      inherit listenAddress;
      enable = smartDevices != [ ];
      devices = smartDevices;
      openFirewall = true;
      firewallRules = ''iifname ${node-vpn-iface} tcp dport ${toString config.services.prometheus.exporters.smartctl.port} counter accept'';
    };
  };

  # envs/victoriametrics only scrapes smartctl on nodes with this label
  services.rke2.nodeLabel = lib.optional (smartDevices != [ ]) "smartctl-exporter=running";
}
