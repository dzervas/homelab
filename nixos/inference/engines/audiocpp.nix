{ audiocpp, espeak-ng, lib, writeShellScriptBin, writeText, ... }: let
  # audio.cpp's server for speech, both models kept loaded in one process (lazy_load and
  # max_loaded_models left at their defaults: load everything at start, no limit). The ids are
  # llama-swap's model name and its alias in /llama-swap/config.yaml. No UI, frontends or log: then
  # nothing is written to disk, uploads are decoded in memory. Packages from
  # `audiocpp_model_manager install <id> --models-root /models/audiocpp`.
  audiocpp-config = {
    backend = "hip";
    device = 0;
    ui = false;
    # Revisit LFM3-Audio-2B as a joint ASR/TTS replacement. First handle OpenClaw's Ogg Opus
    # uploads (llama.cpp v1.0.0 only decodes WAV, MP3 and FLAC here) and compare real voice notes.
    models = [
      (import ./parakeet.nix)
      (import ./kokoro.nix { inherit lib; })
    ];
  };
  # Kokoro's dlopen search list only knows FHS paths. eSpeak-ng finds its data beside the library.
in writeShellScriptBin "audiocpp-serve" ''
  export AUDIOCPP_ESPEAK_LIBRARY=${espeak-ng}/lib/libespeak-ng.so.1
  exec ${audiocpp}/bin/audiocpp_server --config ${writeText "audiocpp-server.json" (builtins.toJSON audiocpp-config)} "$@"
''
