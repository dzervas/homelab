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
  WEBUI_ADMIN_EMAIL: 'username',
  WEBUI_ADMIN_PASSWORD: 'password',
  WEBUI_SECRET_KEY: 'secret-key',
  BRAVE_SEARCH_API_KEY: 'brave-api-key',
};

{
  namespace: k.core.v1.namespace.new(namespace),

  // Bootstrap before serving requests: ENABLE_SIGNUP=false does not block the first local admin signup
  bootstrap:
    externalSecret.new(bootstrap)
    + externalSecret.spec.secretStoreRef.withKind('ClusterSecretStore')
    + externalSecret.spec.secretStoreRef.withName('1password')
    + externalSecret.spec.withData([
      { secretKey: key, remoteRef: { key: '%s/%s' % [namespace, secretFields[key]] } }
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
        { name: 'ENABLE_PERSISTENT_CONFIG', value: 'false' },

        // Use llama-swap's stable routing IDs, not the current engine names
        { name: 'DEFAULT_MODELS', value: 'small' },
        { name: 'BYPASS_MODEL_ACCESS_CONTROL', value: 'true' },
        { name: 'SYSTEM_MODEL', value: 'small' },
        { name: 'TITLE_GENERATION_MODEL', value: 'small' },
        { name: 'FOLLOW_UP_GENERATION_MODEL', value: 'small' },
        { name: 'TAGS_GENERATION_MODEL', value: 'small' },
        { name: 'QUERY_GENERATION_MODEL', value: 'small' },

        // Native MCP uses connectors, not Python Tools or Functions. Grant connector access in the UI
        { name: 'ENABLE_TOOLS', value: 'false' },
        { name: 'ENABLE_FUNCTIONS', value: 'true' },
        { name: 'ENABLE_TETHER', value: 'false' },

        // Speech on llm0 (nixos/inference): Parakeet STT and Kokoro TTS
        { name: 'AUDIO_STT_ENGINE', value: 'openai' },
        { name: 'AUDIO_STT_OPENAI_API_BASE_URL', value: 'https://' + llm0 + '/v1' },
        {
          name: 'AUDIO_STT_OPENAI_API_KEY',
          valueFrom: { secretKeyRef: { name: bootstrap, key: 'OPENAI_API_KEY' } },
        },
        { name: 'AUDIO_STT_MODEL', value: 'parakeet' },
        { name: 'AUDIO_STT_OPENAI_API_REQUEST_FORMAT', value: 'multipart' },
        { name: 'AUDIO_TTS_ENGINE', value: 'openai' },
        { name: 'AUDIO_TTS_OPENAI_API_BASE_URL', value: 'https://' + llm0 + '/v1' },
        {
          name: 'AUDIO_TTS_OPENAI_API_KEY',
          valueFrom: { secretKeyRef: { name: bootstrap, key: 'OPENAI_API_KEY' } },
        },
        { name: 'AUDIO_TTS_MODEL', value: 'kokoro' },
        { name: 'AUDIO_TTS_VOICE', value: 'af_heart' },
        { name: 'AUDIO_TTS_OPENAI_PARAMS', value: std.manifestJsonMinified({ response_format: 'wav' }) },

        { name: 'ENABLE_SUBAGENTS', value: 'true' },

        { name: 'ENABLE_API_KEYS', value: 'true' },
        { name: 'ENABLE_AUTOMATION_WEBHOOKS', value: 'true' },
        { name: 'ENABLE_CHANNELS', value: 'true' },
        { name: 'ENABLE_TEAMS', value: 'true' },
        { name: 'ENABLE_TASKS', value: 'true' },
        { name: 'ENABLE_COMMENTS', value: 'true' },
        { name: 'ENABLE_ENCRYPTED_CHANNELS', value: 'true' },

        { name: 'ENABLE_WEB_SEARCH', value: 'true' },
        { name: 'WEB_SEARCH_ENGINE', value: 'brave' },
        { name: 'BYPASS_WEB_SEARCH_EMBEDDING_AND_RETRIEVAL', value: 'true' },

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
        { name: 'AUTOMATION_MAX_COUNT', value: '10' },
        { name: 'AUTOMATION_MIN_INTERVAL', value: '300' },
        { name: 'AUTOMATION_MAX_CONCURRENT', value: '2' },

        { name: 'CORS_ALLOW_ORIGIN', value: 'https://' + domain },
      ],
    },
  }),

  egress: netpol.egress('open-webui-egress', namespace, { 'app.kubernetes.io/instance': namespace }, {
    // Conduit Push sends notifications to user-registered HTTPS endpoints
    dnsNames: ['*'],
    cidrs: [netpol.internet { ports: [{ port: 443 }] }],
    fqdns: [{ name: llm0 }],
    // llm0's public TLS passthrough uses Traefik on node IPs, including possibly the pod's own node
    entities: [{ entities: ['host', 'remote-node'], ports: [{ port: 443 }] }],
    // Do not share Forgejo's operator-token MCP connection
    endpoints: [{ namespace: 'mcp', labels: { 'app.kubernetes.io/name': 'vresto' }, ports: [{ port: 8000 }] }],
  }),
}
