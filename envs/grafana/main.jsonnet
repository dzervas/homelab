local opsecretLib = import 'docker-service/opsecret.libsonnet';
local tk = import 'github.com/grafana/jsonnet-libs/tanka-util/main.libsonnet';
local gemini = import 'helpers/gemini.libsonnet';
local ingress = import 'helpers/ingress.libsonnet';
local k = import 'k.libsonnet';

local clusterRole = k.rbac.v1.clusterRole;
local helm = tk.helm.new(std.thisFile);

local namespace = 'grafana';
local domain = 'grafana.vpn.dzerv.art';

{
  namespace:
    k.core.v1.namespace.new(namespace)
    + k.core.v1.namespace.metadata.withLabels({ ghcrCreds: 'enabled' }),

  grafana: helm.template('grafana', '../../charts/grafana', {
    namespace: namespace,
    values: {
      testFramework: { enabled: false },
      // Stable storage-grafana-0 claim for the gemini backup
      useStatefulSet: true,
      podLabels: { 'ai/enable': 'true' },

      image: {
        registry: 'ghcr.io',
        repository: 'dzervas/grafana',
        tag: 'latest',
        pullSecrets: ['ghcr-cluster-secret'],
      },
      env: { GF_ENTERPRISE_APP_URL: 'https://' + domain + '/' },

      persistence: { enabled: true, storageClassName: 'longhorn-throwaway' },

      ingress: ingress.hostList(domain),
      networkPolicy: { enabled: true },

      // Datasources and dashboards come from envs/victoriametrics through the sidecars
      // Keep the victoriametrics plugins in sync with its grafana.plugins
      plugins: [
        'grafana-llm-app',
        'victoriametrics-logs-datasource',
        'victoriametrics-metrics-datasource',
      ],
      // Downloaded from grafana.com by the chart's init container
      dashboardProviders: {
        'dashboardproviders.yaml': {
          apiVersion: 1,
          providers: [{
            name: 'default',
            orgId: 1,
            folder: '',
            type: 'file',
            disableDeletion: true,
            options: { path: '/var/lib/grafana/dashboards/default' },
          }],
        },
      },
      dashboards: {
        default: {
          // smartctl_exporter (NixOS, envs/victoriametrics). Its Power on Time panel is hardcoded to the author's instance
          smartctl: { gnetId: 20204, revision: 1, datasource: [{ name: 'DS_PROMETHEUS', value: 'VictoriaMetrics' }] },
        },
      },

      imageRenderer: {
        enabled: true,
        // Fixes a bug with the resulting URL returned to the UI
        renderingCallbackURL: 'http://grafana',
      },

      'grafana.ini': {
        users: { allow_sign_up: false },
        server: { root_url: 'https://' + domain },
        database: {
          // Database locked workarounds: https://github.com/grafana/grafana/issues/68941#issuecomment-1567941013
          wal: true,
          query_retires: 3,
          transaction_retries: 5,
        },
      },

      nodeSelector: { provider: 'oracle' },

      rbac: { useExistingClusterRole: 'grafana' },

      // Allow arbitrary services to create grafana resources through a configmap
      sidecar: {
        enableUniqueFilenames: true,  // Avoid overwrites due to same filenames

        // Needs label `grafana_alert=1`
        alerts: {
          enabled: true,
          resource: 'configmap',
          searchNamespace: 'ALL',
        },

        // Needs label `grafana_dashboard=1`
        dashboards: {
          enabled: true,
          resource: 'configmap',
          searchNamespace: 'ALL',
          defaultFolderName: 'collected',  // target subdirectory in the PV
          // grafana_folder annotation can describe the target folder (within grafana)
          folderAnnotation: 'grafana_folder',
          // Place all collected dashboards under this folder
          provider: { folder: 'Collected' },
        },

        // Needs label `grafana_datasource=1`
        datasources: {
          enabled: true,
          resource: 'configmap',
          searchNamespace: 'ALL',
        },

        // Needs label `grafana_notifier=1`
        notifiers: {
          enabled: true,
          resource: 'configmap',
          searchNamespace: 'ALL',
        },
      },

      // Expected 1Password fields: username, password, license (license.jwt contents)
      admin: {
        existingSecret: 'grafana-op',
        userKey: 'username',
        passwordKey: 'password',
      },
    },
  }),
  grafanaOp: opsecretLib.new('grafana'),

  // Define our own cluster role since by default it has access to all secrets too
  grafanaClusterRole:
    clusterRole.new('grafana')
    + clusterRole.withRules([{
      apiGroups: [''],
      resources: ['configmaps'],
      verbs: ['get', 'list', 'watch'],
    }]),

  grafanaBackup: gemini.backup(namespace, 'storage-grafana-0', [
    { every: 'day', keep: 3 },
    { every: 'week', keep: 4 },
    { every: 'month', keep: 1 },
  ]),
}
