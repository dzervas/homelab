# maya.py's write_config_qwen for unsloth's UD-IQ2_XS: the same `maya` engine on its Qwen path,
# the shards and the n-gram table read in place (the table memory-mapped, never loaded)
{ maya, ... }: let
  mayaShare = "${maya}/share/maya";
  mayaVision = "${maya.vision}/bin/maya-vision";
  qwenDir = "/models/maya/Qwen3.8-Flash-Next/UD-IQ2_XS";
in {
  file = "qwen3.8-flash-next-ud-iq2_xs.json";
  template = "enable_thinking";
  thinkingLevels = [ "low" "medium" "xhigh" ];

  config = {
    exe = "${maya}/libexec/maya/maya";
    args = [
      "--pack"
      "${qwenDir}/pack"
      "--native"
      "${qwenDir}/Qwen3.8-Flash-Next-UD-IQ2_XS-00001-of-00003.gguf"
      "--ple-gguf" # the n-gram table's shard
      "${qwenDir}/Qwen3.8-Flash-Next-UD-IQ2_XS-00003-of-00003.gguf"
      "--ple-io"
      "mmap"
      "--spec"
      "4" # decode windows of up to 4 tokens (prompt-lookup and MTP drafts)
      "--prefill"
      "auto"
      "--expert-cache"
      "auto"
      "--max-context"
      "262144" # the model's native reach
      "--kv"
      "int8"
      "--expert-profile"
      "${qwenDir}/pack/expert-profile.bin"
      # The setup keeps the drafter only where it measures >= 3% faster; `--mtp-max-t 1` turns
      # its drafts off while keeping it loaded (the server needs it)
      "--mtp"
      "${qwenDir}/pack/mtp"
      "--vision" # picture rows at the <|image_pad|> tokens (GENI requests)
    ];
    cwd = mayaShare;
    tokenizer = "${qwenDir}/pack/tokenizer";
    model_name = "qwen3.8-flash-next";
    backend = "hip";
    gpu = [ 0 ];
    # Qwen/Qwen3.8-Flash-Next's card; its template always thinks
    sampling = {
      temperature = 1.0;
      top_p = 0.95;
      top_k = 20;
      min_p = 0.0;
    };
    reasoning_effort = "xhigh";
    # qwen_vision_step: the base model's tower as llama.cpp's mmproj, the vocabulary from the GGUF
    vision = {
      exe = mayaVision;
      mmproj = "${qwenDir}/../vision/mmproj-F16.gguf";
      model = "${qwenDir}/Qwen3.8-Flash-Next-UD-IQ2_XS-00001-of-00003.gguf";
      gpu = true;
    };
  };
}
