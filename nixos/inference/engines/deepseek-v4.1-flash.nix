# DeepSeek-V4.1-Flash-1214 Maya-XS (IQ1_S) on one HIP GPU. Shards 4 and 5 hold the Engram tables;
# the pack indexes all five shards and the matching vision and DSpark files in place.
{ maya, slotDir, ... }: let
  mayaShare = "${maya}/share/maya";
  ablateDir = "/models/maya/refusal-directions";
  ds4Dir = "/models/maya/DeepSeek-V4.1-Flash-1214";
  ds4Pack = "${ds4Dir}/Maya-XS/maya-ds4";
in {
  id = "deepseek-v4.1-flash";
  name = "DeepSeek-V4.1-Flash · Maya-XS";
  aliases = [
    "deepseek-v4-1-flash"
    "ds4"
    "big"
  ];
  paramsByID."deepseek-v4.1-flash-ablate".ablate = true;
  context = 1048576; # ~1.1 KB of caches per position
  file = "deepseek-v4.1-flash-maya-xs.json";
  template = "enable_thinking";
  thinkingLevels = [
    "low"
    "high"
    "max"
  ];
  props.supports_mid_conversation_system_messages = true;

  config = rec {
    exe = "${maya}/libexec/maya/maya-ds4";
    # The published .bin is a GGUF control vector specific to 1214.
    ablate.file = "${ablateDir}/DeepSeek-V4.1-Flash-1214-refusal-direction.bin";
    args = [
      "--pack"
      ds4Pack
      "--tp"
      "1"
      "--threads"
      "on" # one GPU: the chunked prompt path
      "--reserve-mib"
      "1024" # hip_reserve_mib on a Linux APU
      # Vision and DSpark are enabled by default when the pack includes them.
      "--parallel"
      "2"
      "--ablate"
      ablate.file
      "--ablate-default"
      "off" # Only requests with ablate=true use the direction.
    ];
    # serve/server.py reads only a boolean "fast_prefill" (DS4_YOCO_CONE): +12-14% prefill at 2-8K, slightly
    # changes the answers
    fast_prefill = true;

    cwd = mayaShare;
    tokenizer = "${ds4Pack}/tokenizer";
    backend = "hip";
    gpu = [ 0 ];
    # deepseek-ai's card; the encoder's default effort
    sampling = {
      temperature = 1.0;
      top_p = 1.0;
    };
    reasoning_effort = "high";

    env = {
      MAYA_DS4_UMA_HEADROOM_GIB = "4"; # Override Maya's 10% host-RAM margin for shared GPU memory.

      MAYA_DS4_SLOT_CAP = "32";
      MAYA_DS4_SLOT_GB = "512";
      MAYA_DS4_SLOT_DIR = "${slotDir}/ds4-1214"; # Keep the old checkpoint's slots intact for rollback.
      MAYA_DS4_SLOT_KEEP = "1";
      MAYA_DS4_SLOT_DAYS = "7";

      MAYA_DS4_EXPERT_MMQ = "1";
      MAYA_DS4_EXPERT_MMQ_MIN = "1";

      MAYA_DS4_KEEP_THINKING = "1";

      DS4_PROMPT_FAST = "1";

      DS4_ROUND_LOG = "/tmp/ds4-rounds.log";
      # The prompt GEMMs' measured hipBLASLt kernels. The default store is the pack's lt-picks.txt, read-only here,
      # so every engine start measured them again during its first prompts.
      MAYA_DS4_LT_STORE = "${slotDir}/ds4-lt-picks.txt";
    };
  };
}
