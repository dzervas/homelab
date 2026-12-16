{
  id = "gemma-4-12b-it";
  # unsloth/gemma-4-12b-it-GGUF; no projector needed for the utility role.
  file = "gemma-4-12b-it-Q6_K.gguf";
  context = 8192;
  outputs = [ "text" ];
  args = [ "--reasoning" "off" ];
}
