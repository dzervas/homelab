{
  fetchFromGitHub,
  lib,
  llama-cpp,
  nodejs_latest,
  npmHooks,
}:
# Nixpkgs' v1.0.0 predates the Glimmer 1.5 projector (llama.cpp #35153).
(llama-cpp.override { rocmSupport = true; rocmGpuTargets = [ "gfx1151" ]; }).overrideAttrs (finalAttrs: oldAttrs: {
  version = "b13494";
  src = fetchFromGitHub {
    owner = "ggml-org";
    repo = "llama.cpp";
    tag = finalAttrs.version;
    hash = "sha256-Lt0bIYPCXhpVRQcklbKRCo7PI39TA6Xj9puKFk4hkhw=";
  };
  # The new release builds the embedded UI separately; this service only exposes the API.
  nativeBuildInputs = lib.remove npmHooks.npmConfigHook (lib.remove nodejs_latest oldAttrs.nativeBuildInputs);
  npmDeps = null;
  preConfigure = "";
  cmakeFlags = lib.filter (
    flag: !(lib.hasPrefix "-DLLAMA_BUILD_NUMBER:" flag || lib.hasPrefix "-DLLAMA_BUILD_COMMIT:" flag)
  ) oldAttrs.cmakeFlags ++ [
    (lib.cmakeFeature "LLAMA_BUILD_NUMBER" "13494")
    (lib.cmakeFeature "LLAMA_BUILD_COMMIT" "22089e2")
    (lib.cmakeBool "LLAMA_BUILD_UI" false)
    (lib.cmakeBool "LLAMA_USE_PREBUILT_UI" false)
  ];
})
