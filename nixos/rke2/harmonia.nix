{ config, ... }:
let
  signingKey = "/var/lib/harmonia/cache-signing-key";
in
{
  services.harmonia.cache = {
    enable = true;
    signKeyPaths = [ signingKey ];
    settings = {
      bind = "${config.services.rke2.nodeIP}:5000";
      priority = 30; # Prefer the node cache over cache.nixos.org
    };
  };

  systemd.sockets.harmonia = {
    socketConfig.FreeBind = true; # The VPN address may not be up at socket activation
    # Provision a root-only key on each node before advertising the cache to CI
    unitConfig.ConditionPathExists = signingKey;
  };
}
