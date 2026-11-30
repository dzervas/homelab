# gVisor from upstream's prebuilt release instead of nixpkgs' source build. nixpkgs builds runsc from
# the synthetic `go` branch, which upstream does not support (gvisor/gvisor#17831, "Not planned"):
# since 20261116.0 runsc needs sidecar binaries in gvisor-bin/ that the branch can't fully build
# (C helpers), and its systrap seccomp filters are precompiled for amd64 only, so the arm64 Sentry
# panics at boot. The Bazel-built release tarball ships runsc, the shim and gvisor-bin/ together.
# To bump: set version and both sha512s from the .sha512 files next to each tarball.
{
  lib,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
  zstd,
  iproute2,
  iptables,
  procps,
}: let
  version = "20261116.0";
  arch = stdenvNoCC.hostPlatform.uname.processor;
  sha512 = {
    x86_64 = "a34261504066142b6c1cc4d1813bb2d092761675416e350edc98c4cc66469b63b6f41acdeed09681b6c717c00e80e437f5f2f9c8d37705b8a9260632867c2b7d";
    aarch64 = "4f95f25e09e856dd868e05a1ea5ee394bbe0ad0843ece141d161ac592385ee61eb654575c3b71fc6eab974eaa51028ed1a736f4821b4d462c3470b1e6616d5f3";
  };
in
  stdenvNoCC.mkDerivation {
    pname = "gvisor";
    inherit version;

    src = fetchurl {
      url = "https://storage.googleapis.com/gvisor/releases/release/${version}/${arch}/gvisor.tar.zstd";
      sha512 = sha512.${arch};
    };
    sourceRoot = ".";

    nativeBuildInputs = [ makeWrapper zstd ];

    # Upstream's static binaries, kept as shipped. Unlike nixpkgs, /sbin/ldconfig stays unpatched:
    # runsc only runs it for GPU passthrough (nvproxy), which isn't used here.
    dontStrip = true;
    dontPatchELF = true;

    installPhase = ''
      runHook preInstall

      mkdir -p $out/bin
      cp -r runsc containerd-shim-runsc-v1 gvisor-bin $out/bin/

      # Needed for the 'runsc do' subcommand, as in nixpkgs. runsc finds gvisor-bin/ next to the
      # wrapped binary, which stays in bin/.
      wrapProgram $out/bin/runsc \
        --prefix PATH : ${lib.makeBinPath [ iproute2 iptables procps ]}

      runHook postInstall
    '';

    meta = {
      description = "Application Kernel for Containers";
      homepage = "https://gvisor.dev";
      license = lib.licenses.asl20;
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      mainProgram = "runsc";
      platforms = [ "x86_64-linux" "aarch64-linux" ];
    };
  }
