{ inputs, pkgs, ... }: let
  pkgs-stable = import inputs.nixpkgs-stable { system = pkgs.stdenv.system; };
in {
  languages = {
    jsonnet.enable = true;
    rust.enable = true;
    helm = {
      enable = true;
      # Required workaround since helm v4 is not supported:
      # https://github.com/grafana/tanka/issues/1749
      package = pkgs-stable.kubernetes-helm;
    };
    python = {
      enable = true;

      # https://devenv.sh/guides/python/#python_venv
      # venv = {
      #   enable = true;
      #   requirements = ''
      #     kr8s
      #     requests
      #     prometheus-client
      #   '';
      # };
    };
  };

  packages = with pkgs; [
    tanka
    (callPackage ./pkgs/rustanka.nix {})
    jsonnet-bundler
    deploy-rs
    hubble

    pv-migrate
    yq-go
    pv-migrate

    nixos-generators
  ];

  scripts = {
    tk-diff-all.exec = "tk env list --names | xargs -n1 --verbose tk diff -s";
    tk-chart-add.exec = ''test "$#" -eq 4 || echo "Usage: tk-chart-add <repo-url> <repo-name> <chart-name> <chart-version>" && tk tool charts add-repo $2 $1 && tk tool charts add $2/$3@$4'';
    rtk-update-check.exec = ''
      echo "This is going to take some time..."
      echo
      rtk tool charts version-check | \
      jq -r 'map(
      .name + " " + .current_version + (
      if .current_version ==  .latest_version.version then
      " ✅"
      else
      " -> " + .latest_version.version + " 🔃"
      end
      )) | .[]'
    '';

    rtk-ns-apply.exec = "exec rtk apply --ext-code namespaces=$(kubectl get ns -o json | jq -c '[.items[].metadata.name]') $@";

    cnpg.exec = ''
      PRIMARY="$(kubectl -n postgres get pods -l 'cnpg.io/cluster=shared,cnpg.io/instanceRole=primary' -o jsonpath='{.items[0].metadata.name}')"
      echo "PRIMARY=$PRIMARY"
      kubectl -n postgres exec -i "$PRIMARY" -c postgres -- psql -U postgres -d postgres
    '';

    rclone-refresh = {
      description = "Reconnect s3ms and deploy its refreshed OneDrive token to rclone";
      exec = ''
        set -euo pipefail

        if ! rclone config dump | ${pkgs.jq}/bin/jq -e '
          .s3ms | objects | select(.type == "onedrive") |
          (.client_id | strings | length > 0) and (.client_secret | strings | length > 0)
        ' >/dev/null; then
          echo 's3ms must be a OneDrive remote with a configured client ID and secret.' >&2
          exit 1
        fi

        # Answer only the OAuth prompts. Rclone saves the token before returning the drive selection prompt.
        step="$(rclone config update s3ms --non-interactive)"
        if state="$(${pkgs.jq}/bin/jq -er 'select(.Error == "" and .Option.Name == "config_refresh_token") | .State' <<< "$step")"; then
          step="$(rclone config update s3ms --non-interactive --continue --state "$state" --result true)"
        fi
        if ! state="$(${pkgs.jq}/bin/jq -er 'select(.Error == "" and .Option.Name == "config_is_local") | .State' <<< "$step")"; then
          echo 'Rclone did not offer browser authentication for s3ms.' >&2
          exit 1
        fi
        step="$(rclone config update s3ms --non-interactive --continue --state "$state" --result true)"
        if ! ${pkgs.jq}/bin/jq -e '.Error == "" and .Option.Name == "config_type"' >/dev/null <<< "$step"; then
          echo 'Rclone did not finish browser authentication for s3ms.' >&2
          exit 1
        fi

        if ! token="$(rclone config dump | ${pkgs.jq}/bin/jq -ce '
          .s3ms.token | strings | fromjson? | objects |
          select((.refresh_token | strings | length > 0) and (.expiry | strings | length > 0))
        ')"; then
          echo 's3ms has no usable OAuth token in the active rclone config.' >&2
          exit 1
        fi

        # Use the local op wrapper for desktop authentication. Pass the item via stdin, not argv.
        item="$(op item get rclone --vault k8s-secrets --format json --reveal |
          ${pkgs.jq}/bin/jq -ce --rawfile token <(printf '%s' "$token") '
            if ([.fields[] | select(.label == "onedrive-token")] | length) != 1 then
              error("Expected one onedrive-token field on the rclone item")
            else
              (.fields[] | select(.label == "onedrive-token") | .value) = $token
            end
          ')"
        printf '%s\n' "$item" | op item edit rclone --vault k8s-secrets >/dev/null
        unset item token

        es=externalsecret/rclone-secrets-op
        previous="$(kubectl -n rclone get "$es" -o jsonpath='{.status.refreshTime}')"
        kubectl -n rclone annotate "$es" --overwrite "force-sync=$(${pkgs.coreutils}/bin/date +%s%N)"

        # Ready can remain true from the previous sync; wait for a new successful refresh.
        deadline=$((SECONDS + 120))
        while (( SECONDS < deadline )); do
          status="$(kubectl -n rclone get "$es" --request-timeout=5s -o json)"
          if ${pkgs.jq}/bin/jq -e --arg previous "$previous" '
            (.status.refreshTime // "") > $previous and
            any(.status.conditions[]?; .type == "Ready" and .status == "True")
          ' >/dev/null <<< "$status"; then
            kubectl -n rclone rollout restart statefulset/rclone-rc
            exec kubectl -n rclone rollout status statefulset/rclone-rc --timeout=120s
          fi
          ${pkgs.coreutils}/bin/sleep 2
        done

        echo 'ExternalSecret did not report a new successful sync; rclone was not restarted.' >&2
        exit 1
      '';
    };

    pis-kube.exec = ''
      set -eu
      dir="$DEVENV_STATE/agent-kube"
      mkdir -p -m 700 "$dir"
      ctx=gr
      cluster=$(kubectl config view -o jsonpath="{.contexts[?(@.name==\"$ctx\")].context.cluster}")
      server=$(kubectl config view -o jsonpath="{.clusters[?(@.name==\"$cluster\")].cluster.server}")
      ca=$(kubectl config view --raw -o jsonpath="{.clusters[?(@.name==\"$cluster\")].cluster.certificate-authority-data}")

      (umask 077; kubectl --context "$ctx" -n kube-system create token agent-readonly --duration=8h > "$dir/token")
      cat > "$dir/config" <<EOF
      apiVersion: v1
      kind: Config
      clusters: [{name: $ctx, cluster: {server: $server, certificate-authority-data: $ca}}]
      users: [{name: agent, user: {tokenFile: $dir/token}}]
      contexts: [{name: agent, context: {cluster: $ctx, user: agent}}]
      current-context: agent
      EOF

      exec pis --env KUBECONFIG="$dir/config" "$@"
    '';
  };

  env = {
    TANKA_PAGER = "${pkgs.bat}/bin/bat -p -l yaml";

    OUTPUT_PATH = "/tmp/dns.json";
    INGRESS_CLASS = "vpn";
    DOMAIN_SUFFIX = ".ts.dzerv.art";
    PYTHONUNBUFFERED = "1";

    CLIPROXYAPI_TOKEN = "op://k8s-secrets/cliproxyapi/password";
    CLIPROXYAPI_URL = "https://ai.vpn.dzerv.art";
  };

  enterShell = ''
    echo "Changing context to gr"
    kubectx gr
  '';
}
