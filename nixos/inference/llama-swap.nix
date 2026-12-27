# llama-swap and every engine it spawns (child processes share the unit's sandbox)
# run in a chroot holding only /nix/store, the read-only /models and /engines,
# and a writable cache dir. Loopback-only networking and only the
# GPU devices are reachable.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cacheDir = "/var/cache/llama-swap";
  # Maya parks conversations it switches away from here (their state and token ids), so switching
  # back doesn't re-read the prompt. Emptied at every engine start (no MAYA_GLM_SLOT_KEEP).
  slotDir = "/models/maya/slot-cache";
  engines = pkgs.callPackage ./engines { inherit slotDir; };

  # JSON is accepted by llama-swap's YAML loader. The immutable path is in ExecStart so
  # a NixOS switch restarts the service onto the new config; no writable copy to sync.
  configFile = pkgs.writeText "llama-swap.yaml" (builtins.toJSON (import ./llama-swap-config.nix {
    inherit lib;
    models = engines.llamaSwapModels;
  }));

  builderDir = {
    user = "builder";
    group = "builder";
    mode = "0755";
  };
in
{
  # caddy.nix lists the engines' models for pi's llama.cpp provider
  _module.args.inferenceCatalog = engines.catalog;
  environment.etc."llama-swap/config.yaml".source = configFile;

  users = {
    # Owns /engines and /models, so engines are built and models downloaded
    # without root. llama-swap only gets read access.
    users.builder = {
      isSystemUser = true;
      group = "builder";
      home = "/engines";
      shell = pkgs.bashInteractive;
      packages = with pkgs.maya; [
        qwen-pack
        ds4-pack
        ds4-vision
        ik2-pack
        pkgs.hipfire # `hipfire pull` into /models/hipfire
        pkgs.audiocpp # `audiocpp_model_manager install` into /models/audiocpp
        pkgs.gufo # `env GUFO_MODELS_DIR=/models/gufo gufo model install <id>`
        pkgs.loom # `loom-fetch` into /models/loom for standalone A/B tests
      ];
    };
    groups.builder = { };

    # A fixed user rather than DynamicUser, so the slot cache under /models can be its own
    users.llama-swap = {
      isSystemUser = true;
      group = "llama-swap";
    };
    groups.llama-swap = { };
  };

  # Maya's server keeps every request's pictures and their encodings in a tempfile.mkdtemp() folder
  # while the model runs. The service's private /tmp and /var/tmp (confinement's PrivateTmp) live in
  # the host's, so keep those in RAM. In-unit alternatives lose to the confinement module: a
  # TemporaryFileSystem under PrivateTmp is shadowed by its bind mounts, PrivateTmp = false makes
  # both inaccessible, and it can't take PrivateTmp = "disconnected" (it negates it as a boolean).
  boot.tmp.useTmpfs = true;
  fileSystems."/var/tmp" = {
    device = "tmpfs";
    fsType = "tmpfs";
    options = [
      "mode=1777"
      "nosuid"
      "nodev"
    ];
  };

  systemd = {
    tmpfiles.settings.inference = {
      "/engines".d = builderDir;
      "/models".d = builderDir;
      "/models/huggingface".d = builderDir;
      "/models/llama.cpp".d = builderDir;
      "/models/maya".d = builderDir;
      "/models/hipfire".d = builderDir;
      "/models/audiocpp".d = builderDir;
      "/models/gufo".d = builderDir;
      "/models/loom".d = builderDir;
      ${slotDir}.d = {
        user = "llama-swap";
        group = "llama-swap";
        mode = "0700";
      };

    };

    services.llama-swap = {
      description = "llama-swap model and engine switcher";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];

      environment = {
        # JIT caches (vLLM, Triton, torch) need somewhere writable
        HOME = cacheDir;
        XDG_CACHE_HOME = cacheDir;

        HF_HOME = "/models/huggingface";
        HF_HUB_OFFLINE = "1"; # No network: never try to download
        LLAMA_CACHE = "/models/llama.cpp";

        # Maya: the server's lines stay on stdout (no log file beside the config) and no token-count file
        STRATA_SERVER_LOG = "0";
        MAYA_SAVINGS_PATH = "off";

        # Prebuilt engines in /engines run through the nix-ld shim in /lib64. Point
        # it at store paths, /run/current-system isn't in the chroot.
        NIX_LD = pkgs.stdenv.cc.bintools.dynamicLinker;
        NIX_LD_LIBRARY_PATH = lib.makeLibraryPath config.programs.nix-ld.libraries;
      };

      confinement.enable = true;

      serviceConfig = {
        ExecStart = "${lib.getExe pkgs.llama-swap} --listen=127.0.0.1:8080 --config=${configFile}";
        Restart = "on-failure";
        RestartSec = 3;

        User = "llama-swap";
        Group = "llama-swap";
        CacheDirectory = "llama-swap";
        # /var/lib/llama-swap, kept across restarts: llama-swap's activity store (`store.path` in
        # config.yaml; timings and token counts per request - bodies only with captures, which
        # captureBuffer: 0 keeps off)
        StateDirectory = "llama-swap";
        UMask = "0077";
        MemoryMax = "185G"; # Last-resort cap for accounted memory, not a GPU or host-RAM reserve.
        LimitMEMLOCK = "infinity"; # Gufo's GPU buffers on unified memory.

        BindReadOnlyPaths = [
          # The whole store, not just the closure: engines built by `builder` link
          # against arbitrary store paths
          "/nix/store"
          "/lib64"
          "/usr/bin/env" # Shebangs of engine scripts
          # `localhost` (llama-swap's default proxy, engines' own) - without it Go falls back to DNS on [::1]:53
          "/etc/hosts"
          "/models"
          "/engines"
          "${engines}:/opt/engines"
        ];
        # The only writable spot in /models (mounted over the read-only /models above)
        BindPaths = [ slotDir ];

        # Host /dev is mounted but only the GPU and the NPU are openable (kfd, DRM render nodes and
        # the XDNA2 accel node, all 0666 via udev) besides the null/zero/random/tty basics
        PrivateDevices = false;
        DevicePolicy = "closed";
        DeviceAllow = [
          "/dev/kfd rw"
          "char-drm rw"
          "/dev/accel/accel0 rw" # hipfire's NPU prefill (raw amdxdna ioctls)
        ];

        # Only caddy (and the engines, via llama-swap) over loopback
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];

        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        LockPersonality = true;
        ProtectClock = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectProc = "invisible";
        RemoveIPC = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
        ];
        SystemCallErrorNumber = "EPERM";
        # No MemoryDenyWriteExecute: vLLM/Triton/ROCm JIT-compile kernels
      };
    };
  };
}
