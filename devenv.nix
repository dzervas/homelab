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
