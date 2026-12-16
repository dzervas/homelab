# Nix-packaged engines, bind-mounted read-only at /opt/engines in the llama-swap sandbox.
# The hand-managed /llama-swap/config.yaml can use that path without naming a store derivation.
{
  buildEnv,
  callPackage,
  lib,
  llama-cpp,
  maya,
  slotDir,
  writeTextDir,
}: let
  mayaModels = [
    (callPackage ./glm-5.3-flash.nix { inherit slotDir; })
    (callPackage ./qwen3.8-flash-next.nix {})
    (callPackage ./deepseek-v4.1-flash.nix { inherit slotDir; })
    (callPackage ./qwen4-35b-a3b.nix { inherit slotDir; })
  ];
  llamaModels = [
    (import ./gemma-4-12b-it.nix)
    (import ./clef-flash.nix)
  ];
  llamaCpp = llama-cpp.override { rocmSupport = true; rocmGpuTargets = [ "gfx1151" ]; };

  # Pi needs model and template metadata without waking an engine.
  catalog = lib.concatMap (
    model: let
      inherit (model.config) args;
      context = lib.toInt (
        lib.elemAt args (lib.lists.findFirstIndex (arg: arg == "--max-context") null args + 1)
      );
      props = {
        chat_template = model.template;
        chat_template_caps = {
          supports_reasoning_effort = true;
          reasoning_effort_levels = model.thinkingLevels;
        };
      }
      // (model.props or {});
    in map (id: {
      inherit id context props;
      inputs = [
        "text"
        "image"
      ];
      outputs = [ "text" ];
    }) ([ model.config.model_name ] ++ (model.aliases or []))
  ) mayaModels
  ++ map (model: {
    inherit (model) id context outputs;
    inputs = [ "text" ];
    props = {};
  }) llamaModels;

  # Native llama-swap entries for the host's config; model files are provisioned by builder.
  llamaSwapModels = lib.listToAttrs (
    map (model: {
      name = model.id;
      value = {
        cmd = "/opt/engines/bin/llama-server --port \${PORT} "
        + lib.escapeShellArgs (
          [
            "--host"
            "127.0.0.1"
            "--model"
            "/models/llama.cpp/${model.file}"
            "--alias"
            model.id
            "--ctx-size"
            (toString model.context)
            "--parallel"
            "1"
            "--n-gpu-layers"
            "all"
            "--no-mmproj"
            "--no-webui"
          ]
          ++ (model.args or [])
        );
        ttl = 0;
        capabilities = { inherit (model) context; "in" = [ "text" ]; out = model.outputs; };
      };
    }) llamaModels
  );
in buildEnv {
  name = "inference-engines";
  passthru = { inherit catalog llamaSwapModels; };
  paths = [
    maya
    llamaCpp
    (callPackage ./hipfire.nix {})
    (callPackage ./audiocpp.nix {})
  ]
  ++ map (model: writeTextDir "etc/maya/${model.file}" (builtins.toJSON model.config)) mayaModels;
}
