{ slotDir }: rec {
  id = "qwen3.8-flash-next";
  name = "Qwen3.8-Flash-Next · hipfire MQ4 XTS (NPU prefill)";
  aliases = [ "qwen3-8-flash-next" "qwen" ];
  context = 262144; # Hipfire's card limit; available memory can limit the usable context.
  inputs = [ "text" ];
  outputs = [ "text" ];
  cmd = "/opt/engines/bin/hipfire-serve 127.0.0.1:\${PORT} --model qwen3.8:flash-next --max-seq ${toString context} --idle-timeout 0";
  swap.env = [
    "HIPFIRE_SESSION_CACHE_DISK_BYTES=137438953472" # 128 GiB
    "HIPFIRE_SESSION_CACHE_DIR=${slotDir}/hipfire-qwen"
    "HIPFIRE_SERVE_VMM_BATCH=1"
    "HIPFIRE_CONTINUOUS_BATCH_SIZE=4"
  ];
}
