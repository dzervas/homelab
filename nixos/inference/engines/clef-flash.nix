{
  id = "clef-flash";
  # ggml-org/Clef-Flash-GGUF; the native decision checkpoint, not a chat model.
  file = "Clef-Flash-Q4_K_M.gguf";
  context = 4096;
  outputs = [ "decisions" ];
}
