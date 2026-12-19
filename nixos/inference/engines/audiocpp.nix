{ audiocpp, espeak-ng, lib, writeShellScriptBin, writeText, ... }: let
  parakeet = import ./parakeet.nix;
  kokoro = import ./kokoro.nix { inherit lib; };
  # Keep both speech models loaded in one process. No UI, frontends or log: then
  # nothing is written to disk, uploads are decoded in memory. Packages from
  # `audiocpp_model_manager install <id> --models-root /models/audiocpp`.
  audiocpp-config = {
    backend = "hip";
    device = 0;
    ui = false;
    # Revisit LFM3-Audio-2B as a joint ASR/TTS replacement. First handle OpenClaw's Ogg Opus
    # uploads (llama.cpp v1.0.0 only decodes WAV, MP3 and FLAC here) and compare real voice notes.
    models = [ parakeet kokoro ];
  };
  # Kokoro's dlopen search list only knows FHS paths. eSpeak-ng finds its data beside the library.
in {
  package = writeShellScriptBin "audiocpp-serve" ''
    export AUDIOCPP_ESPEAK_LIBRARY=${espeak-ng}/lib/libespeak-ng.so.1
    exec ${audiocpp}/bin/audiocpp_server --config ${writeText "audiocpp-server.json" (builtins.toJSON audiocpp-config)} "$@"
  '';

  model = {
    inherit (parakeet) id;
    name = "Parakeet / Kokoro";
    aliases = [ kokoro.id ];
    inputs = [ "text" "audio" ];
    outputs = [ "text" "audio" ];
    cmd = "/opt/engines/bin/audiocpp-serve --port \${PORT}";
    swap = {
      ttl = 0;
      filters.stripParams = "voice_ref"; # A JSON path here would make audio.cpp read a server-local file.
    };
  };
}
