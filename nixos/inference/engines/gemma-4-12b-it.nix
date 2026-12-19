{
  id = "gemma-4-12b-it";
  name = "Gemma 4 12B IT · QAT Q4_K_XL";
  aliases = [ "gemma-4" "gemma" "tiny" ];
  file = "gemma-4-12B-it-qat-UD-Q4_K_XL.gguf";
  context = 8192;
  outputs = [ "text" ];
  args = [ "--reasoning" "off" ];
}
