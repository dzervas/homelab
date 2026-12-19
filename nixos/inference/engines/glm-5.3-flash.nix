# maya.py's write_config for a GLM HIP quant on a unified-memory APU (Strix Halo). Lives in the
# store on purpose: Maya keeps web-chat answers in answers/ beside its config and writes the
# config back from its dashboard, and a read-only folder refuses both.
{ lib, maya, slotDir, ... }: let
  mayaShare = "${maya}/share/maya";
  mayaVision = "${maya.vision}/bin/maya-vision";
in {
  id = "glm-5.3-flash";
  name = "GLM-5.3-Flash · Maya-M";
  aliases = [ "glm-5-3-flash" "glm" ];
  context = 1048576; # ~12.5 KB of pinned RAM per token with --kv-streaming on
  file = "glm-5.3-flash-maya-m.json";
  template = "reasoning_effort";
  thinkingLevels = [ "low" "high" "max" ];

  config = {
    exe = "${maya}/libexec/maya/maya";
    args = [
      "--glm-pack"
      "/models/maya/GLM-5.3-Flash/Maya-M/pack"
      "--expert-cache"
      "auto"
      "--prefill"
      "auto"
      "--kv-streaming"
      "on"
      "--expert-profile"
      "${mayaShare}/data/expert-profile-glm.bin"
    ];
    cwd = mayaShare;
    tokenizer = "/models/maya/GLM-5.3-Flash/Maya-M/pack/tokenizer";
    backend = "hip";
    gpu = [ 0 ];
    # GLM's generation_config, Maya's default effort
    sampling = {
      temperature = 1.0;
      top_p = 0.95;
    };
    reasoning_effort = "max";
    env = {
      STRATA_GLM_RESERVE_MB = "1024"; # hip_reserve_mib on a Linux APU
      STRATA_GLM_RAM_HEADROOM_GB = "8";
      STRATA_GLM_SPLIT = "0"; # one GPU
      STRATA_GLM_PREFILL_SUB = "1024";
      STRATA_GLM_PREFILL_MB = "6144"; # >= 96 GB of RAM

      # Parked conversations on the NVMe instead of the read-only pack folder. A slot is the KDA
      # state (~150 MB) plus the KV latents (~12.5 KB a token): ~1.6 GB at 128K, ~13 GB at 1M,
      # written and read back whole on a switch. 512 GB holds ~38 full 1M conversations; the
      # least recently used go first, and the engine never leaves the disk below 8 GB free.
      STRATA_GLM_SLOT_DIR = "${slotDir}/glm";
      STRATA_GLM_SLOTS = "64";
      STRATA_GLM_SLOT_GB = "512";
      # Every hipBLASLt version's table for the arch; the engine picks the one matching its hipBLASLt,
      # or plain hipBLAS when none does. Ordered as maya.py sorts them.
      STRATA_HIPBLASLT_TUNING =
        lib.concatMapStringsSep ":" (v: "${mayaShare}/tools/hip/gfx1151-glm-hipblaslt-${v}.txt")
          [
            "100202"
            "100401"
            "100401-b"
            "100500"
          ];
    };
    # No "log": the server would tee its lines and the engine's stderr into it

    # vision_step: maya-vision starts only while a request's new pictures are encoded, in GPU memory
    # the model lends it. The tower and its tokenizer are the same for every GLM-5.3-Flash quant.
    vision = {
      exe = mayaVision;
      mmproj = "/models/maya/GLM-5.3-Flash/vision/mmproj-GLM-5.3-Flash-F16.gguf";
      model = "/models/maya/GLM-5.3-Flash/vision/GLM-5.3-Flash-vocab.gguf";
      gpu = true;
    };
  };
}
