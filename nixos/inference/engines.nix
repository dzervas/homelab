# Nix-packaged engines, bind-mounted read-only at /opt/engines in the llama-swap sandbox, so the
# hand-managed /llama-swap/config.yaml never names a store path. A change here changes the unit,
# so llama-swap restarts with it on switch.
{
  audiocpp,
  buildEnv,
  espeak-ng,
  hipfire,
  lib,
  maya,
  slotDir,
  writeShellScriptBin,
  writeText,
  writeTextDir,
}: let
  mayaShare = "${maya}/share/maya";
  mayaVision = "${maya.vision}/bin/maya-vision";

  # maya.py's write_config for a GLM HIP quant on a unified-memory APU (Strix Halo). Lives in the
  # store on purpose: Maya keeps web-chat answers in answers/ beside its config and writes the
  # config back from its dashboard, and a read-only folder refuses both.
  glm-maya-m = {
    exe = "${maya}/libexec/maya/maya";
    args = [
      "--glm-pack"
      "/models/maya/GLM-5.3-Flash/Maya-M/pack"
      "--max-context"
      "1048576" # GLM-5.3's own reach. ~12.5 KB of pinned RAM per token with --kv-streaming on: ~13 GB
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
    model_name = "glm-5.3-flash";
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

  # maya.py's write_config_qwen for unsloth's UD-IQ2_XS: the same `maya` engine on its Qwen path,
  # the shards and the n-gram table read in place (the table memory-mapped, never loaded)
  qwenDir = "/models/maya/Qwen3.8-Flash-Next/UD-IQ2_XS";
  qwen-ud-iq2_xs = {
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

  # maya.py's write_config_ds4 for Maya-XS (v2) on one HIP GPU: the `maya-ds4` engine, the Engram
  # tables and the DSpark drafter indexed into its pack by maya-ds4-pack
  ds4Dir = "/models/maya/DeepSeek-V4.1-Flash";
  deepseek-maya-xs = {
    exe = "${maya}/libexec/maya/maya-ds4";
    args = [
      "--pack"
      "${ds4Dir}/Maya-XS/maya-ds4"
      "--max-context"
      "1048576" # the model's own reach; ~1.1 KB of caches a position
      "--tp"
      "1"
      "--threads"
      "on" # one GPU: the chunked prompt path
      "--reserve-mib"
      "1024" # hip_reserve_mib on a Linux APU
      # (no --vision off: the engine runs the tower maya-ds4-vision made, indexed into the pack)
      # The setup writes `none` until its calibration measures drafting faster; this box holds the
      # whole model, where drafting pays. `none` frees the drafter's memory if it measures slower.
      # "--dspark"
      # "on"
      "--parallel"
      "4"
    ];
    # serve/server.py reads only a boolean "fast_prefill" (DS4_YOCO_CONE): +12-14% prefill at 2-8K, slightly
    # changes the answers
    fast_prefill = true;

    cwd = mayaShare;
    tokenizer = "${ds4Dir}/Maya-XS/maya-ds4/tokenizer";
    model_name = "deepseek-v4.1-flash";
    backend = "hip";
    gpu = [ 0 ];
    # deepseek-ai's card; the encoder's default effort
    sampling = {
      temperature = 1.0;
      top_p = 1.0;
    };
    reasoning_effort = "high";

    env = {
      MAYA_DS4_SLOTS = "32";
      MAYA_DS4_SLOT_GB = "512";
      MAYA_DS4_SLOT_DIR = "${slotDir}/ds4";
      MAYA_DS4_SLOT_KEEP = "1";
      MAYA_DS4_SLOT_DAYS = "7";

      MAYA_DS4_EXPERT_MMQ = "1";
      MAYA_DS4_EXPERT_MMQ_MIN = "1";

      MAYA_DS4_KEEP_THINKING = "1";

      DS4_ROUND_LOG = "/tmp/ds4-rounds.log";
      # The prompt GEMMs' measured hipBLASLt kernels. The default store is the pack's lt-picks.txt, read-only here,
      # so every engine start measured them again during its first prompts.
      MAYA_DS4_LT_STORE = "${slotDir}/ds4-lt-picks.txt";
    };
  };

  # maya.py's write_config_ik2 for Maya's Maya-L (NVFP4): the `maya-ik2` engine reading the GGUF in place.
  # On an APU it keeps every expert in memory (~18 GB, plus 4 GiB of FP8 cache at 256K), small enough
  # to stay loaded beside DeepSeek's ~121 GB. The folder holds tools/ik2/download.json's files: the
  # GGUF, the drafter and the vision tower (peasantsmith/Inkling-2-Mini-Maya-GGUF), and maya-ik2-pack's
  # tokenizer.
  inklingDir = "/models/maya/Inkling-2-Mini";
  inkling-maya-l = {
    exe = "${maya}/libexec/maya/maya-ik2";
    args = [
      "--model"
      "${inklingDir}/Inkling-2-Mini-Maya-L-NVFP4.gguf"
      "--max-context"
      "1048576"
      "--draft"
      "${inklingDir}/dspark-Inkling-2-Mini-Q8_0.gguf"
      # `auto` times the drafter against plain decoding at the first start, but only on requests the
      # server writes into its own data folder, read-only here; without them the engine drafts unmeasured,
      # so say it outright (`off` to compare by hand).
      "--drafting"
      "on"
    ];
    cwd = mayaShare;
    tokenizer = "${inklingDir}/maya-ik2/tokenizer";
    model_name = "inkling-2-mini";
    backend = "hip";
    gpu = [ 0 ];
    # thinkingmachines' generation_config. Effort for requests that name none: `low` (0.2) instead of the
    # template's `high` (0.9), the quick model's whole point; requests still pick their own.
    sampling = {
      temperature = 1.0;
      top_p = 1.0;
    };
    reasoning_effort = "low";
    env = {
      IK2_KV = "fp8";
      # The prompt GEMMs' measured hipBLASLt kernels; the default store is lt-picks.txt beside the
      # read-only GGUF, so every start would measure them again
      IK2_LT_STORE = "${slotDir}/ik2-lt-picks.txt";

      IK2_SESSION_CACHE_GB = "32";
    };
    # ik2_vision_step: no text model, the server writes the template's picture markers itself
    vision = {
      exe = mayaVision;
      mmproj = "${inklingDir}/mmproj-Inkling-2-Mini-BF16.gguf";
      gpu = true;
    };
  };

  # hipfire's serve with this box's model folder. Its state (serve.pid, kernel cache, verified-file
  # records) goes to $HOME/.hipfire, the sandbox's writable cache dir. Session state stays in RAM:
  # the session cache's disk tier is off by default and parked multi-slot sessions spill to
  # $TMPDIR/hipfire-swap-<pid> (tmpfs, llama-swap.nix).
  hipfire-serve = writeShellScriptBin "hipfire-serve" ''
    export HIPFIRE_MODELS_DIR=/models/hipfire
    # The model registry bundled in the binary, never refreshed from GitHub
    export HIPFIRE_NO_REGISTRY_FETCH=1
    exec ${hipfire}/bin/hipfire serve "$@"
  '';

  # audio.cpp's server for speech, both models kept loaded in one process (lazy_load and
  # max_loaded_models left at their defaults: load everything at start, no limit). The ids are
  # llama-swap's model name and its alias in /llama-swap/config.yaml. No UI, frontends or log: then
  # nothing is written to disk, uploads are decoded in memory. Packages from
  # `audiocpp_model_manager install <id> --models-root /models/audiocpp`.
  audiocppDir = "/models/audiocpp";
  audiocpp-config = {
    backend = "hip";
    device = 0;
    ui = false;
    models = [
      {
        # parakeet_tdt_q8_0. Uploads in WAV, or MP3/FLAC/Ogg Opus through the audio_decode frontend
        # (overlays/audiocpp.nix)
        id = "parakeet";
        family = "parakeet_tdt";
        path = "${audiocppDir}/Parakeet-TDT-0.6B-v3-GGUF/parakeet-tdt-0.6b-v3-q8_0.gguf";
        task = "asr";
        mode = "offline";
      }
      {
        # kokoro_82m_q8_0, its 54 voices built in (request `voice` takes their ids, e.g. am_michael)
        id = "kokoro";
        family = "kokoro_tts";
        path = "${audiocppDir}/Kokoro-82M-GGUF/kokoro-82m-q8_0.gguf";
        task = "tts";
        mode = "offline";
        default_voice_preset.voice_id = "af_heart";
        # An unknown voice is an error, and OpenAI clients default to these names. Kokoro ships
        # namesakes of all but shimmer.
        voice_presets = lib.mapAttrs (_: voice_id: { inherit voice_id; }) {
          alloy = "af_alloy";
          echo = "am_echo";
          fable = "bm_fable";
          nova = "af_nova";
          onyx = "am_onyx";
          shimmer = "af_sky";
        };
      }
    ];
  };
  # Kokoro phonemizes English (and es/fr/hi/it/pt) through eSpeak-ng, dlopen()ed at runtime: its
  # search list only knows FHS paths, so name the library (its data is found beside it)
  audiocpp-serve = writeShellScriptBin "audiocpp-serve" ''
    export AUDIOCPP_ESPEAK_LIBRARY=${espeak-ng}/lib/libespeak-ng.so.1
    exec ${audiocpp}/bin/audiocpp_server --config ${writeText "audiocpp-server.json" (builtins.toJSON audiocpp-config)} "$@"
  '';

  # The Maya models as caddy.nix's llama.cpp router stand-in lists them. The IDs are llama-swap's model
  # names in /llama-swap/config.yaml, which match each config's model_name.
  catalog = map
    (c: {
      id = c.model_name;
      context = lib.toInt (
        lib.elemAt c.args (lib.lists.findFirstIndex (arg: arg == "--max-context") null c.args + 1)
      );
    })
    [
      glm-maya-m
      qwen-ud-iq2_xs
      deepseek-maya-xs
      inkling-maya-l
    ];
in buildEnv {
  name = "inference-engines";
  passthru = { inherit catalog; };
  paths = [
    maya
    hipfire-serve
    audiocpp-serve
    (writeTextDir "etc/maya/glm-5.3-flash-maya-m.json" (builtins.toJSON glm-maya-m))
    (writeTextDir "etc/maya/qwen3.8-flash-next-ud-iq2_xs.json" (builtins.toJSON qwen-ud-iq2_xs))
    (writeTextDir "etc/maya/deepseek-v4.1-flash-maya-xs.json" (builtins.toJSON deepseek-maya-xs))
    (writeTextDir "etc/maya/inkling-2-mini-maya-l.json" (builtins.toJSON inkling-maya-l))
  ];
}
