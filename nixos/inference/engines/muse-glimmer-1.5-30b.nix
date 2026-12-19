let
  dir = "Muse-Glimmer-1.5-unsloth";
in {
  id = "muse-glimmer-1.5-30b";
  name = "Muse Glimmer 1.5 30B · UD Q4_K_XL";
  aliases = [
    "muse-glimmer"
    "muse"
  ];
  # Unsloth's conversions of Meta's INT4 checkpoint and DFlash-2 drafter.
  file = "${dir}/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf";
  mmproj = "${dir}/mmproj-Muse-Glimmer-1.5-30B-Q4_K_M.gguf";
  # context = 32768; # Leave room for the other resident models; 1M is the checkpoint limit.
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
    "/models/llama.cpp/${dir}/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf"
    "--spec-draft-ngl"
    "all"
    "--spec-draft-n-max"
    "4"
  ];
}
