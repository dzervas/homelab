{
  id = "clef-flash";
  name = "Clef Flash 9B · Q4_K_M";
  aliases = [ "clef" "decisions" ];
  # ggml-org/Clef-Flash-GGUF; the native decision checkpoint, not a chat model.
  file = "Clef-Flash-Q4_K_M.gguf";
  context = 4096;
  outputs = [ "decisions" ];
  args = [ "--reasoning" "off" ];
}
