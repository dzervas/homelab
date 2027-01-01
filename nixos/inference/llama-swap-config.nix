{ lib, models }: let
  groups = {
    big = {
      swap = true;
      exclusive = true;
      members = [
        "qwen3.8-flash-next"
        "deepseek-v4.1-flash"
        # Don't run both Gufo candidates, or a Gufo candidate and a big Maya
        # model, at the same time until their memory usage is measured here.
        "deepseek-v4.1-flash-gufo"
        "qwen4-35b-a3b-gufo"
        "nemochonk-nano-95b-a7b-strigid" # Its resident weights cannot coexist with DeepSeek.
      ];
    };
    small = {
      persistent = false;
      swap = false;
      exclusive = false;
      members = [
        "qwen4-35b-a3b"
        "muse-glimmer-1.5-30b-ora"
      ];
    };
    # Match the implicit group formerly assigned by llama-swap to the ungrouped Gemma.
    utility = {
      swap = true;
      exclusive = true;
      members = [ "gemma-4-12b-it" ];
    };
    speech = {
      persistent = true;
      swap = false;
      exclusive = false;
      members = [
        "parakeet"
        "muse-glimmer-1.5-30b"
        "clef-flash"
      ];
    };
  };
  preload = [
    "parakeet"
    "muse-glimmer-1.5-30b-ora"
    "clef-flash"
  ];
  members = lib.concatMap (group: group.members) (builtins.attrValues groups);
  ids = builtins.attrNames models;
in assert lib.assertMsg (
  lib.sort builtins.lessThan members == ids
) "llama-swap routing groups must cover every model ID exactly once";
assert lib.assertMsg (lib.all (
  id: builtins.hasAttr id models
) preload) "llama-swap preload references an unknown model ID";
{
  inherit models;
  captureBuffer = 0; # Never retain request/response bodies in llama-swap.
  healthCheckTimeout = 1800; # Maya only listens once the model has loaded and warmed expert caches.
  includeAliasesInList = true;
  logToStdout = "both";
  store.path = "/var/lib/llama-swap/metrics.db";
  globalTTL = 43200;
  routing.router = {
    use = "group";
    settings = { inherit groups; };
  };
  hooks.on_startup = { inherit preload; };
}
