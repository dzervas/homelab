# audio.cpp: ggml engine for speech models (Parakeet, Kokoro, Chatterbox, Qwen3-TTS, ...) whose
# audiocpp_server speaks OpenAI's /v1/audio/{speech,transcriptions}. Built with upstream's own
# .devops/nix/package.nix (its flake's `rocm-gfx1151` output) against this flake's nixpkgs.
# Upstream builds the ggml CPU kernels with -march=native (ENGINE_ENABLE_NATIVE_CPU): fine while
# the builder's CPU is a subset of llm0's Zen 5 (the Zen 4 laptop is), a newer one would SIGILL.
{
  callPackage,
  fetchFromGitHub,
  applyPatches,
  libogg,
  opusfile,
}: let
  version = "0.9.6";
  src = fetchFromGitHub {
    owner = "0xShug0";
    repo = "audio.cpp";
    tag = "v${version}";
    hash = "sha256-LZZqnLZfiW5ygBVU/Sb8GEZE6e9HXznpeo9PuWifIrg=";
  };

  # The optional server frontends (upstream's external/audio.cpp-server-frontends submodule, at the
  # head its Docker images build against the latest release). The core only takes WAV uploads; the
  # audio_decode frontend converts other formats before the core sees them.
  # Local patch, not upstream yet: Ogg Opus decoding (Telegram/WhatsApp voice notes, what OpenClaw
  # forwards as-is) through opusfile, and deleting each decoded temp WAV after the request instead
  # of keeping it until the server exits. Drop it once upstream has both.
  frontends = applyPatches {
    name = "audio.cpp-server-frontends";
    src = fetchFromGitHub {
      owner = "0xShug0";
      repo = "audio.cpp-server-frontends";
      rev = "fba668d4312d4387686bc864a07525e0295752cb";
      hash = "sha256-eUawtrWCFt+bDHV4U4XReb6Bh/79iTuKmOyftB9jfsE=";
    };
    patches = [ ./audiocpp-frontends-opus.patch ];
  };
in ((callPackage "${src}/.devops/nix/scope.nix" {
  inherit version;
  python-scripts = callPackage "${src}/.devops/nix/python-scripts.nix" {};
}).audiocpp.override {
  rocmSupport = true;
  rocmGpuTargets = [ "gfx1151" ];
}).overrideAttrs (old: {
  # opusfile's pkg-config file requires ogg, which nixpkgs doesn't propagate
  buildInputs = old.buildInputs ++ [ opusfile libogg ];
  cmakeFlags = old.cmakeFlags ++ [
    "-DAUDIOCPP_BUILD_SERVER_FRONTENDS=ON"
    "-DAUDIOCPP_SERVER_FRONTENDS_DIR=${frontends}"
    "-DAUDIOCPP_SERVER_FRONTEND_MODULES=audio_decode"
    "-DAUDIOCPP_AUDIO_DECODE_OPUS=ON"
  ];
})
