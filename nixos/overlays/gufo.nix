{
  lib,
  stdenvNoCC,
  fetchurl,
  coreutils,
}: stdenvNoCC.mkDerivation rec {
  pname = "gufo";
  version = "0.45.0";

  src = fetchurl {
    url = "https://github.com/gufo-org/gufo/releases/download/v${version}/gufo-v${version}-linux-x86_64.tar.gz";
    hash = "sha256-CYOzaEUrPAWbgpr2aiYZaLuORIixGUShZZki2DAQjAs=";
  };

  # Keep the release's matching glibc, patched ROCr, and gfx1150/gfx1151 kernels intact.
  # The upstream launchers call the bundled loader, not the NixOS ELF interpreter.
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall

    bundle="$out/libexec/gufo"
    mkdir -p "$out/bin" "$bundle"
    cp -a . "$bundle/"
    for launcher in gufo gufo-server ffmpeg ffprobe; do
      # Follow launcher symlinks even when the service has no coreutils on PATH.
      substituteInPlace "$bundle/bin/$launcher" \
        --replace-fail '$(readlink ' '$(${coreutils}/bin/readlink '
      patchShebangs --host "$bundle/bin/$launcher"
    done
    ln -s ../libexec/gufo/bin/gufo ../libexec/gufo/bin/gufo-server "$out/bin/"

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    PATH= "$out/bin/gufo" --version | grep -F 'gufo version ${version} ('

    runHook postInstallCheck
  '';

  meta = with lib; {
    description = "Inference engine for AMD Ryzen AI APUs";
    homepage = "https://github.com/gufo-org/gufo";
    license = licenses.mit;
    sourceProvenance = [ sourceTypes.binaryNativeCode ];
    mainProgram = "gufo";
    platforms = [ "x86_64-linux" ];
  };
}
