{ pkgs, ... }: {
  imports = [
    ./caddy.nix
    ./llama-swap.nix
    ./telemetry.nix
  ];

  environment.systemPackages = with pkgs; [
    python3Packages.huggingface-hub # hf cli
    amdgpu_top
    openssl # to generate api keys
    tmux
  ];
}
