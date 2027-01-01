# Runtime closure mounted at /opt/engines, plus both projections of the model registry.
{
  buildEnv,
  callPackage,
  gufo,
  lib,
  maya,
  slotDir,
  writeTextDir,
}: let
  mayaModels = [
    (callPackage ./deepseek-v4.1-flash.nix { inherit slotDir; })
    (callPackage ./qwen4-35b-a3b.nix { inherit slotDir; })
  ];
  llamaModels = [
    (import ./gemma-4-12b-it.nix)
    (import ./clef-flash.nix)
  ] ++ (import ./muse-glimmer-1.5-30b.nix);
  speech = callPackage ./audiocpp.nix {};
  mayaPrivacy = {
    # Clients cannot opt into answer/history retention, replay or server-side MCP.
    store = false;
    background = false;
    strata_resume = false;
    strata_mcp = false;
  };
  # The adapters own the context flags so extra engine arguments can't override the catalog.
  checkContextArgs =
    args: lib.all (arg: builtins.match "(-c|--ctx-size|--max-context)(=.*)?" arg == null) args;
  aliasIDs = model: (model.aliases or []) ++ builtins.attrNames (model.paramsByID or {});

  mayaConfig = model:
  assert lib.assertMsg (checkContextArgs model.config.args)
    "${model.id}: set context on the model, not in args";
  model.config
  // {
    model_name = model.id;
    args = model.config.args ++ [
      "--max-context"
      (toString model.context)
    ];
  };
  mayaEntry = model:
  model
  // {
    inputs = [
      "text"
      "image"
    ];
    outputs = [ "text" ];
    cmd = "/opt/engines/bin/maya-server --config /opt/engines/etc/maya/${model.file} --host 127.0.0.1 --port \${PORT}";
    swap.filters = {
      setParams = mayaPrivacy;
    }
    // lib.optionalAttrs (model ? paramsByID) {
      # llama-swap applies these after setParams, so they must not touch the privacy keys.
      setParamsByID = lib.mapAttrs (
        _: params:
        assert lib.assertMsg (lib.all (key: !(builtins.hasAttr (lib.removeSuffix "?" key) mayaPrivacy)) (
          builtins.attrNames params
        )) "${model.id}: an alias cannot override Maya privacy settings";
        params
      ) model.paramsByID;
    };
  };
  llamaEntry = model: let
    args = model.args or [];
  in
  assert lib.assertMsg (checkContextArgs args) "${model.id}: set context on the model, not in args";
  model
  // {
    inputs = [ "text" ] ++ lib.optional (model ? mmproj) "image";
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
      ]
      ++ (
        if model ? mmproj then
          [
            "--mmproj"
            "/models/llama.cpp/${model.mmproj}"
          ]
        else
          [ "--no-mmproj" ]
      )
      ++ [ "--no-webui" ]
      ++ args
    );
    swap.ttl = 0;
  };

  catalogModels = map mayaEntry mayaModels
  ++ map llamaEntry llamaModels
  ++ [
    (import ./qwen3.8-flash-next.nix { inherit slotDir; })
    (callPackage ./nemochonk-nano-strigid.nix {})
  ]
  ++ (callPackage ./gufo.nix {});
  models = catalogModels ++ [ speech.model ];
  ids = lib.concatMap (model: [ model.id ] ++ aliasIDs model) models;

  # Ordinary aliases get /props too, without cluttering Pi's picker. Behavior-changing
  # aliases (setParamsByID) get their own picker entry. Speech stays on native /v1/models.
  catalog = lib.concatMap (
    model:
    map (id: {
      inherit id;
      inherit (model) context inputs outputs;
      listed = id == model.id || builtins.hasAttr id (model.paramsByID or {});
      props = {
        chat_template_caps = {
          # OpenClaw defaults to no tools unless the router advertises support.
          supports_tool_calls = builtins.elem "text" model.outputs;
        }
        // lib.optionalAttrs (model ? template) {
          supports_reasoning_effort = true;
          reasoning_effort_levels = model.thinkingLevels;
        };
      }
      // lib.optionalAttrs (model ? template) { chat_template = model.template; }
      // (model.props or {});
    }) ([ model.id ] ++ aliasIDs model)
  ) catalogModels;

  llamaSwapModels = lib.listToAttrs (
    map (model: {
      name = model.id;
      value = (model.swap or {}) // {
        inherit (model) cmd name;
        aliases = aliasIDs model;
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = model.checkEndpoint or "/health";
        capabilities = {
          "in" = model.inputs;
          out = model.outputs;
        }
        // lib.optionalAttrs (model ? context) { inherit (model) context; };
      };
    }) models
  );
in assert lib.assertMsg (
  lib.length ids == lib.length (lib.unique ids)
) "inference model IDs and aliases must be unique";
assert lib.assertMsg (lib.all (
  model: !(model ? context) || (builtins.isInt model.context && model.context > 0)
) models) "inference model contexts must be positive token counts";
buildEnv {
  name = "inference-engines";
  passthru = { inherit catalog llamaSwapModels; };
  paths = [
    gufo
    maya
    (callPackage ./llama-cpp.nix {})
    (callPackage ./hipfire.nix {})
    speech.package
  ]
  ++ map (
    model: writeTextDir "etc/maya/${model.file}" (builtins.toJSON (mayaConfig model))
  ) mayaModels;
}
