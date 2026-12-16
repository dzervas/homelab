{ lib, ... }: {
  # kokoro_82m_q8_0, its 54 voices built in (request `voice` takes their ids, e.g. am_michael)
  id = "kokoro";
  family = "kokoro_tts";
  path = "/models/audiocpp/Kokoro-82M-GGUF/kokoro-82m-q8_0.gguf";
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
