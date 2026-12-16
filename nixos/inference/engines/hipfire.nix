# hipfire's serve with this box's model folder. Its state (serve.pid, kernel cache, verified-file
# records) goes to $HOME/.hipfire, the sandbox's writable cache dir. Session state stays in RAM:
# the session cache's disk tier is off by default and parked multi-slot sessions spill to
# $TMPDIR/hipfire-swap-<pid> (tmpfs, llama-swap.nix).
{ hipfire, writeShellScriptBin, ... }:
writeShellScriptBin "hipfire-serve" ''
  export HIPFIRE_MODELS_DIR=/models/hipfire
  # The model registry bundled in the binary, never refreshed from GitHub
  export HIPFIRE_NO_REGISTRY_FETCH=1
  exec ${hipfire}/bin/hipfire serve "$@"
''
