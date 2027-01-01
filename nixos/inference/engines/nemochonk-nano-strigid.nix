{ lib, strigid, ... }: let
  dir = "/models/llama.cpp/NemoChonk-Nano-95B-A7B";
  id = "nemochonk-nano-95b-a7b-strigid";
  context = 1048576;
in {
  inherit id context;
  name = "NemoChonk Nano 95B-A7B · Strigid UD-Q4_K_XL";
  inputs = [ "text" "image" ];
  outputs = [ "text" ];
  template = "reasoning_effort";
  thinkingLevels = [ "low" "high" "max" ];
  checkEndpoint = "/ready";

  # Use the store path: Strigid's upstream package also ships bin/gufo.
  cmd = "${strigid}/bin/strigid serve --host 127.0.0.1 --port \${PORT} "
  + lib.escapeShellArgs [
    "--sessions"
    "1"
    "llm"
    "--model"
    "${dir}/UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf"
    "--mtp-model"
    "${dir}/mtp-NemoChonk-Nano-95B-A7B-Preview-Q8_0.gguf"
    "--speculative"
    "mtp"
    "--mmproj"
    "${dir}/mmproj-BF16.gguf"
    "--served-model-name"
    id
    "--context"
    (toString context)
    "--reasoning-effort"
    "low"
    "--cache-ram-bytes"
    "8589934592" # Keep warm agent prefixes in RAM only; no disk checkpoint cache.
  ];
}
