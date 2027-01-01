{
  outputs = { self, nixpkgs, deploy-rs, disko, strigid, ... }: let
    machines = {
      srv0 = {
        hostIndex = "150";
        hostIP = "10.13.37.120";
        publicKey = "KGm/C81/0PyagQN8V4we8hnVvCLg22NKoUM/Nh3htBw=";
        provider = "homelab";
      };
      srv1 = {
        hostIndex = "151";
        hostIP = "10.13.37.121";
        publicKey = "F0VlSG5gHIVwD+nIxxynsip55bEeHuC3IrPwQ9HBoko=";
        provider = "homelab";
        system = "aarch64-linux";
      };
      fra0 = {
        hostIndex = "200";
        hostIP = "152.70.165.139";
        publicKey = "nJLpWuGE+NQA5k1nSAgTeFMpGbyGuT4ZAfi2OzsKjzY=";
        provider = "oracle";
        role = "server";
        system = "aarch64-linux";
      };
      fra1 = {
        hostIndex = "201";
        hostIP = "130.162.36.16";
        publicKey = "gdS1om0jFmLu3omuE+aMwFpW1iMse0wjVEkPgZB67xs=";
        provider = "oracle";
        role = "server";
        system = "aarch64-linux";
      };
      eu0 = {
        hostIndex = "202";
        hostIP = "62.83.198.5";
        publicKey = "4msoLjt5hyylcGZ38yPkmzavWA/vjy5RG8LaTbsl/Hg=";
        provider = "netcup";
        role = "server";
      };
    };

    # Not part of the cluster: no RKE2 and no wg0 mesh
    standalone = {
      gr0 = { role = "server"; rke2 = false; };
      gr1 = { role = "agent"; rke2 = false; };
      llm0.role = "llm";
    };

    strigidPackage = strigid.packages.x86_64-linux.strigid;
    inherit (import ./nixos/mkMachines.nix { inherit disko nixpkgs strigidPackage; }) mkMachines mkNode;
  in {
    # For a fresh install:
    # nixos-anywhere --flake .#local0 --target-host root@<host> --generate-hardware-config nixos-generate-config ./hosts/srv0.nix
    # nixos-anywhere --flake .#local0 --target-host root@<host>
    # For a rebuild:
    # nixos-rebuild switch --flake .#srv0 --target-host root@srv0.lan
    nixosConfigurations = mkMachines machines // mkMachines standalone;

    # deploy-rs stuff
    deploy.nodes = builtins.mapAttrs (name: machine: mkNode self nixpkgs deploy-rs name machine) (
      machines // standalone
    );
    checks = builtins.mapAttrs (_system: deployLib: deployLib.deployChecks self.deploy) deploy-rs.lib;

    packages."x86_64-linux" = let
      overlay = import ./nixos/overlays;
      pkgs = nixpkgs.legacyPackages."x86_64-linux";
    in overlay pkgs pkgs // { strigid = strigidPackage; };
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    deploy-rs.url = "github:serokell/deploy-rs";

    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    # Use upstream's gfx1151 build with its matching ROCm and patched ROCr.
    strigid.url = "github:strigid-ai/strigid/v0.8.0?dir=engine";
  };
}
