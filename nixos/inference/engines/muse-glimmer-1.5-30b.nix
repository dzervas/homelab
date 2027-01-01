let
  unslothDir = "Muse-Glimmer-1.5-unsloth";
  oraDir = "Muse-Glimmer-1.5-ora";
  mkModel = { id, name, aliases, file, draft }: {
    inherit id name aliases file;
    mmproj = "${unslothDir}/mmproj-Muse-Glimmer-1.5-30B-Q4_K_M.gguf";
    context = 1048576;
    outputs = [ "text" ];
    template = "reasoning_effort";
    thinkingLevels = [
      "low"
      "medium"
      "high"
      "xhigh"
    ];
    args = [
      "--jinja"
      "--reasoning-effort"
      "low"
      "--flash-attn"
      "on"
      "--spec-type"
      "draft-dflash2"
      "--spec-draft-model"
      "/models/llama.cpp/${draft}"
      "--spec-draft-ngl"
      "all"
      "--spec-draft-n-max"
      "4"
    ];
  };
in [
  (mkModel {
    id = "muse-glimmer-1.5-30b";
    name = "Muse Glimmer 1.5 30B · UD Q4_K_XL";
    aliases = [ "muse-glimmer" "muse" ];
    file = "${unslothDir}/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf";
    draft = "${unslothDir}/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf";
  })
  (mkModel {
    id = "muse-glimmer-1.5-30b-ora";
    name = "Muse Glimmer 1.5 30B · Ora 3.1 bpw";
    aliases = [ "small" ];
    file = "${oraDir}/Muse-Glimmer-1.5-30B-Ora-3.1bpw.gguf";
    draft = "${oraDir}/dflash-Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf";
  })
]
