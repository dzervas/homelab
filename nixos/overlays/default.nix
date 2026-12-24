_final: prev: {
  audiocpp = prev.callPackage ./audiocpp.nix {};
  # nix-update:gufo
  gufo = prev.callPackage ./gufo.nix {};
  gvisor = prev.callPackage ./gvisor.nix {};
  hipfire = prev.callPackage ./hipfire.nix {};
  # nix-update:llamaswap-exporter --version=branch
  llamaswap-exporter = prev.callPackage ./llamaswap-exporter.nix {};
  # nix-update:loom
  loom = prev.callPackage ./loom.nix {};
  maya = prev.callPackage ./maya.nix {};
  sysbox-mgr = prev.callPackage ./sysbox-mgr.nix {};
  sysbox-fs = prev.callPackage ./sysbox-fs.nix {};
  sysbox-runc = prev.callPackage ./sysbox-runc.nix {};

  # nix-update:llama-swap --subpackage ui
  # nixpkgs 26.11 has v268 (Go 1.27, embed_ui, the ui/ source root); only the version is ours
  llama-swap = prev.llama-swap.overrideAttrs (
      finalAttrs: old: {
        version = "270";
        # nixpkgs' fetcher, keeping its leaveDotGit/postFetch that writes COMMIT and SOURCE_DATE_EPOCH
        src = old.src.override {
          tag = "v${finalAttrs.version}";
          hash = "sha256-OReJ4mR+eA8ZOSgGp+dBKFenR0TkLOmIk88GVmCevkk=";
        };
        vendorHash = "sha256-ESaG4DYGGlK+tPM9qHMcDSI0TLkg+DdMC6E8ik0jxIw=";

        # Merged, not replaced: buildGoModule keeps overrideModAttrs in passthru. The UI follows
        # the package's version and src by itself (ui.nix takes finalPackage).
        passthru = old.passthru // {
          ui = old.passthru.ui.overrideAttrs (
            uiFinal: uiOld: {
              npmDepsHash = "sha256-vUYkqIfHE7nbpbDVMk8tCOQOP5c9rdr8dGBBBBKj0rc=";
              # buildNpmPackage makes npmDeps from its original arguments, so the hash doesn't reach
              # it through overrideAttrs: rebuild it from the final ones
              npmDeps = prev.fetchNpmDeps {
                inherit (uiFinal) src sourceRoot postPatch;
                name = "${uiFinal.pname}-${uiFinal.version}-npm-deps";
                hash = uiFinal.npmDepsHash;
              };
            }
          );
        };
      }
    );
}
