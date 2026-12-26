{ lib, ... }: let
  mkModel = {
    id,
    name,
    model,
    thinkingLevels,
    args ? [],
  }: let
    context = 1048576;
  in {
    inherit
      id
      name
      context
      thinkingLevels
      ;
    inputs = [
      "text"
      "image"
    ];
    outputs = [ "text" ];
    template = "enable_thinking";
    checkEndpoint = "/ready";
    cmd = "/opt/engines/bin/gufo serve --host 127.0.0.1 --port \${PORT} "
    + lib.escapeShellArgs (
      [
        "--no-download"
        "llm"
        "--model"
        model
        "--served-model-name"
        id
        "--context"
        (toString context)
        "--sessions"
        "1"
        "--cache-ram-bytes"
        "8589934592"
      ]
      ++ args
    );
    # The builder installs weights in advance; no disk prompt cache or traces.
    swap.env = [ "GUFO_MODELS_DIR=/models/gufo" ];
  };
in [
  # Keep the existing Maya IDs intact until we can test these on llm0. Gufo uses
  # different GGUFs, not the current Maya packs.
  (mkModel {
    id = "deepseek-v4.1-flash-gufo";
    name = "DeepSeek-V4.1-Flash · Gufo UD-Q2_K_XL";
    model = "deepseek41-q2";
    thinkingLevels = [
      "low"
      "high"
      "max"
    ];
    # Use Gufo's documented Strix Halo cache budget even on Gorgon Halo to
    # leave room for the persistent engines and the existing small group.
    args = [
      "--stream-experts"
      "--expert-cache-bytes"
      "98784247808"
    ];
  })
  (mkModel {
    id = "qwen4-35b-a3b-gufo";
    name = "Qwen4 35B · Gufo UD-Q4_K_XL";
    model = "qwen4-35b-a3b-q4";
    thinkingLevels = [
      "low"
      "high"
      "xhigh"
    ];
  })
]
