local externalSecrets = import 'external-secrets.libsonnet';
local tk = import 'github.com/grafana/jsonnet-libs/tanka-util/main.libsonnet';
local netpol = import 'helpers/netpol.libsonnet';
local timezone = import 'helpers/timezone.libsonnet';
local k = import 'k.libsonnet';

local externalSecret = externalSecrets.nogroup.v1.externalSecret;
local helm = tk.helm.new(std.thisFile);

local namespace = 'open-webui';
local domain = 'chat.vpn.dzerv.art';
local llm0 = 'llm0.dzerv.art';
local bootstrap = 'open-webui-op';
local secretFields = {
  OPENAI_API_KEY: 'llm0-api-key',
  WEBUI_ADMIN_EMAIL: 'admin-email',
  WEBUI_ADMIN_PASSWORD: 'admin-password',
  WEBUI_SECRET_KEY: 'secret-key',
};

{
  namespace: k.core.v1.namespace.new(namespace),

  // Bootstrap before serving requests: ENABLE_SIGNUP=false does not block the first local admin signup
  bootstrap:
    externalSecret.new(bootstrap)
    + externalSecret.spec.secretStoreRef.withKind('ClusterSecretStore')
    + externalSecret.spec.secretStoreRef.withName('1password')
    + externalSecret.spec.withData([
      { secretKey: key, remoteRef: { key: namespace, property: secretFields[key] } }
      for key in std.objectFields(secretFields)
    ]),

  openWebui: helm.template(namespace, '../../charts/open-webui', {
    namespace: namespace,
    values: {
      ollama: { enabled: false },
      pipelines: { enabled: false },
      // Single replica uses SQLite and an in-process WebSocket manager
      websocket: { manager: '', redis: { enabled: false } },
      openaiBaseApiUrl: 'https://' + llm0 + '/v1',
      openaiApiKeyExistingSecret: bootstrap,
      openaiApiKeyExistingSecretKey: 'OPENAI_API_KEY',
      podLabels: { 'mcp/enable': 'true' },
      podSecurityContext: { seccompProfile: { type: 'RuntimeDefault' } },
      containerSecurityContext: {
        allowPrivilegeEscalation: false,
        capabilities: { drop: ['ALL'] },
      },
      readinessProbe: { httpGet: { path: '/health', port: 'http' } },
      route: {
        enabled: true,
        hostnames: [domain],
        parentRefs: [{ name: 'traefik-gateway', namespace: 'traefik', sectionName: 'websecure-vpn' }],
      },
      extraEnvFrom: [{ secretRef: { name: bootstrap } }],
      extraEnvVars: [
        { name: 'TZ', value: timezone },
        { name: 'WEBUI_URL', value: 'https://' + domain },
        { name: 'WEBUI_AUTH_COOKIE_SECURE', value: 'true' },
        { name: 'WEBUI_SESSION_COOKIE_SECURE', value: 'true' },
        { name: 'ENABLE_SIGNUP', value: 'false' },

        // Use llama-swap's stable routing IDs, not the current engine names
        {
          name: 'OPENAI_API_CONFIGS',
          value: std.manifestJsonMinified({ '0': { model_ids: ['big', 'small', 'tiny'] } }),
        },
        { name: 'DEFAULT_MODELS', value: 'tiny' },

        // Native MCP uses connectors, not Python Tools or Functions. Grant connector access in the UI
        { name: 'ENABLE_TOOLS', value: 'false' },
        { name: 'ENABLE_FUNCTIONS', value: 'false' },
        { name: 'ENABLE_TETHER', value: 'false' },
        {
          name: 'TOOL_SERVER_CONNECTIONS',
          value: std.manifestJsonMinified([{
            type: 'mcp',
            url: 'http://vresto.mcp.svc:8000/mcp',
            path: '',
            auth_type: 'none',
            info: { id: 'vresto', name: 'Vresto' },
            config: { enable: true },
          }]),
        },

        // Run chat code in the browser, not on a server-side Jupyter kernel
        { name: 'ENABLE_CODE_EXECUTION', value: 'true' },
        { name: 'CODE_EXECUTION_ENGINE', value: 'pyodide' },
        { name: 'ENABLE_CODE_INTERPRETER', value: 'true' },
        { name: 'CODE_INTERPRETER_ENGINE', value: 'pyodide' },

        // Grant Features > Automations to a group: the permission also grants sandboxed Code actions
        { name: 'ENABLE_AUTOMATIONS', value: 'true' },
        { name: 'ENABLE_AUTOMATION_WEBHOOKS', value: 'false' },
        { name: 'AUTOMATION_MAX_COUNT', value: '10' },
        { name: 'AUTOMATION_MIN_INTERVAL', value: '300' },
        { name: 'AUTOMATION_MAX_CONCURRENT', value: '2' },
      ],
    },
  }),

  egress: netpol.egress('open-webui-egress', namespace, { 'app.kubernetes.io/instance': namespace }, {
    fqdns: [{ name: llm0 }],
    // llm0's public TLS passthrough uses Traefik on node IPs, including possibly the pod's own node
    entities: [{ entities: ['host', 'remote-node'], ports: [{ port: 443 }] }],
    // Do not share Forgejo's operator-token MCP connection
    endpoints: [{ namespace: 'mcp', labels: { 'app.kubernetes.io/name': 'vresto' }, ports: [{ port: 8000 }] }],
  }),
}
