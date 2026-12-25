{ modulesPath, lib, ... }: {
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  boot.initrd.availableKernelModules = [
    "ata_piix"
    "uhci_hcd"
    "virtio_pci"
    "sr_mod"
    "virtio_blk"
  ];
  nixpkgs.hostPlatform = "x86_64-linux";

  disko.devices.disk.root.device = "/dev/vda";
  disko.devices.lvm_vg.mainpool.lvs.longhorn.size = lib.mkForce "100G";

  setup = {
    provider = "netcup";
    isEFI = false; # No EFI partition required in QEMU
  };

  system.stateVersion = "26.11";

  services.rke2.serverAddr = lib.mkForce "https://10.20.30.200:9345";
}
