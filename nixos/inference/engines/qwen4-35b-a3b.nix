# maya.py's write_config_qwen4moe for the DASLab GGUF. The engine reads the files in place;
# --ple names the table directly so it does not need a symlink named as the second shard.
{ maya, slotDir, ... }: let
  mayaShare = "${maya}/share/maya";
  ablateDir = "/models/maya/refusal-directions";
  qwen4Dir = "/models/maya/Qwen4-35B";
in {
  id = "qwen4-35b-a3b";
  name = "Qwen4 35B · GSQ-RCO IQ3 XXS";
  aliases = [ "qwen4-35b" "qwen4" "small" ];
  paramsByID.qwen4-35b-a3b-ablate.ablate = true;
  context = 1048576;
  file = "qwen4-35b-a3b-gsq-rco-iq3-xxs.json";
  template = "enable_thinking";
  thinkingLevels = [ "low" "high" "xhigh" ];

  config = rec {
    exe = "${maya}/libexec/maya/maya-qwen4moe";
    ablate.file = "${ablateDir}/Qwen4-35B-A3B-refusal-direction.gguf";
    args = [
      "--serve"
      "--model"
      "${qwen4Dir}/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"
      "--kv"
      "q8"
      "--backend"
      "hip"
      "--reserve-gb"
      "1.0"
      "--drafting"
      "auto" # calibrate the built-in MTP drafter
      "--cal-file"
      "${slotDir}/qwen4-gsq-rco-iq3_xxs-cal.json"
      "--ple"
      "${qwen4Dir}/ngram/Qwen4-35B-A3B-ngram-BF16.gguf"
      "--mmproj"
      "${qwen4Dir}/mmproj-Qwen4-35B-A3B-BF16.gguf"
      "--ablate"
      ablate.file
      "--ablate-default"
      "off"
    ];
    cwd = mayaShare;
    tokenizer = "${qwen4Dir}/maya-qwen4moe/tokenizer";
    backend = "hip";
    gpu = [ 0 ];
    # Qwen/Qwen4-35B-A3B's card, thinking mode
    sampling = {
      temperature = 1.0;
      top_p = 0.95;
      top_k = 20;
      min_p = 0.0;
    };
    reasoning_effort = "high";
    env = {
      MAYA_Q4_SLOT_KEEP = "1";
      MAYA_Q4_SLOT_CAP = "16";
      # Maya saves the most recent conversations on clean exit; the model directory is read-only.
      MAYA_Q4_SLOT_FILE = "${slotDir}/qwen4-gsq-rco-iq3_xxs.q4slots";
      MAYA_Q4_SLOT_FILE_MIB = "16384";
    };
  };
}
