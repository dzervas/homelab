{
  lib,
  stdenv,
  autoPatchelfHook,
  fetchurl,
  python3Packages,
}:
python3Packages.buildPythonPackage rec {
  pname = "hrx-loom";
  # The loom-fun Qwen4-35B-A3B-UD-Q4_K_XL card uses this SDK release.
  version = "0.3.0";
  format = "wheel";

  # The release asset is byte-identical to PyPI's wheel; fetchPypi's short URL returns 404.
  src = fetchurl {
    url = "https://github.com/ROCm/hrx-system/releases/download/v${version}/hrx_loom-${version}-py3-none-manylinux_2_39_x86_64.whl";
    hash = "sha256-YlK7DfJiNRF1vbLEqsoi/6Y9gNeRZZqk0vpckqCvQm8=";
  };

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib ];
  dependencies = [ python3Packages.huggingface-hub ];

  postInstall = ''
    # The upstream bubblewrap helper assumes /usr/bin tools and FHS library paths
    # inside its sandbox. Run native loom-serve directly under the service sandbox.
    rm "$out/bin/loom-serve-sandbox"
  '';

  pythonImportsCheck = [
    "huggingface_hub"
    "loom.model.fetch_main"
  ];

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    "$out/bin/loom-serve" --help >/dev/null
    "$out/bin/loom-fetch" --help >/dev/null

    runHook postInstallCheck
  '';

  meta = with lib; {
    description = "AMD Loom SDK for compiling and serving machine learning models";
    homepage = "https://github.com/ROCm/hrx-system";
    license = licenses.WITH licenses.asl20 licenses.llvm-exception;
    sourceProvenance = with sourceTypes; [ binaryNativeCode ];
    mainProgram = "loom-serve";
    platforms = [ "x86_64-linux" ];
  };
}
