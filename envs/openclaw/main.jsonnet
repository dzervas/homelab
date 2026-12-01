local cilium = import 'cilium.libsonnet';
local externalSecrets = import 'external-secrets.libsonnet';
local affinity = import 'helpers/affinity.libsonnet';
local netpol = import 'helpers/netpol.libsonnet';
local timezone = import 'helpers/timezone.libsonnet';
local k = import 'k.libsonnet';
local lab = import 'labsonnet.libsonnet';

local mcp = import '../mcp/main.jsonnet';

local cnp = cilium.cilium.v2.ciliumNetworkPolicy;
local password = externalSecrets.generators.v1alpha1.password;
local externalSecret = externalSecrets.nogroup.v1.externalSecret;
local statefulSet = k.apps.v1.statefulSet;

local namespace = 'openclaw';
local domain = 'claw.vpn.dzerv.art';
local authSecretName = 'openclaw-auth';
local image = 'ghcr.io/openclaw/openclaw:latest-browser';
local labels = { 'app.kubernetes.io/name': 'openclaw' };
local nsKey = 'k8s:io.kubernetes.pod.namespace';

// Bootstrap once; shared MCP entries are refreshed on startup, other UI/agent edits survive
// Existing PVCs must set gateway.auth to { mode: 'token' } before this rollout
local config = {
  gateway: {
    mode: 'local',
    bind: 'lan',
    port: 18789,
    publicOrigin: 'https://' + domain,
    // Forwarded client attribution still needs Traefik trust in token mode
    trustedProxies: ['10.200.0.0/16'],
    allowRealIpFallback: true,
    // Token comes from OPENCLAW_GATEWAY_TOKEN, not the persisted config
    auth: { mode: 'token' },
  },
  models: {
    providers: {
      llm0: {
        baseUrl: 'https://llm0.dzerv.art/v1',
        timeoutSeconds: 600,
        apiKey: '${LLM0_API_KEY}',
        api: 'openai-completions',
        models: [
          {
            id: 'deepseek-v4.1-flash',
            name: 'DeepSeek v4.1 Flash',
            reasoning: true,
            input: ['text', 'image'],
            contextWindow: 1048576,
            contextTokens: 983040,
            maxTokens: 65536,
            compat: {
              supportsUsageInStreaming: true,
              supportsReasoningEffort: true,
              maxTokensField: 'max_tokens',
              supportsStrictMode: false,
              thinkingFormat: 'deepseek',
              supportedReasoningEfforts: ['low', 'medium', 'high', 'xhigh'],
            },
          },
          {
            id: 'qwen3.8-flash-next',
            name: 'Qwen 3.8 Flash Next',
            reasoning: true,
            input: ['text', 'image'],
            contextWindow: 262144,
            contextTokens: 196608,
            compat: {
              supportsUsageInStreaming: true,
              supportsReasoningEffort: true,
              maxTokensField: 'max_tokens',
              supportsStrictMode: false,
              thinkingFormat: 'qwen-chat-template',
              supportedReasoningEfforts: ['low', 'medium', 'xhigh'],
              reasoningEffortMap: { high: 'xhigh' },
            },
          },
          {
            id: 'inkling-2-mini',
            name: 'Inkling 2 Mini',
            reasoning: true,
            input: ['text', 'image'],
            contextWindow: 262144,
            contextTokens: 196608,
            compat: {
              supportsUsageInStreaming: true,
              supportsReasoningEffort: true,
              maxTokensField: 'max_tokens',
              supportsStrictMode: false,
              // The chat template's named levels (none, minimal, low, medium, high, xhigh, max)
              supportedReasoningEfforts: ['minimal', 'low', 'medium', 'high', 'xhigh'],
            },
          },
        ],
      },
    },
  },
  mcp: {
    servers: {
      [name]: mcp.config[name] { transport: 'streamable-http', enabled: true }
      for name in std.objectFields(mcp.config)
    } + {
      // Acts as the token's n8n user; only workflows enabled for MCP can be run
      n8n: {
        url: 'https://auto.vpn.dzerv.art/mcp-server/http',  // via traefikVpn egress
        headers: { Authorization: 'Bearer ${MCP_N8N_TOKEN}' },
        transport: 'streamable-http',
        enabled: true,
      },
    },
  },
  // Speech on llm0 (nixos/inference): audio.cpp's Parakeet and Kokoro behind its OpenAI-style routes.
  // Voice notes are uploaded as they arrive (Ogg Opus), llm0's audio.cpp decodes them.
  tools: {
    media: {
      models: [{
        provider: 'openai',
        model: 'parakeet',
        baseUrl: 'https://llm0.dzerv.art/v1',
        // An API-key profile holding LLM0_API_KEY, created once by hand (the audio entry has no
        // key field): openclaw models auth paste-api-key --provider openai --profile-id openai:llm0
        profile: 'openai:llm0',
        capabilities: ['audio'],
      }],
      audio: { enabled: true },
    },
  },
  tts: {
    auto: 'inbound',  // answer voice notes with voice
    provider: 'openai',
    providers: {
      openai: {
        apiKey: '${LLM0_API_KEY}',
        baseUrl: 'https://llm0.dzerv.art/v1',
        model: 'kokoro',
        speakerVoice: 'af_heart',
        // audio.cpp only returns WAV; asking for opus/mp3 would mislabel it. Without ffmpeg in the
        // image OpenClaw can't make Opus voice notes of it, so replies arrive as audio files.
        responseFormat: 'wav',
      },
    },
  },

  browser: {
    enabled: true,
    headless: true,
    noSandbox: false,  // Chromium's nested sandbox cannot run inside gVisor
    // OpenClaw launches Chromium itself, bypassing Patchright's launch flags
    extraArgs: ['--disable-blink-features=AutomationControlled'],
  },

  plugins: { entries: { 'device-pair': { config: { publicUrl: 'wss://' + domain } } } },
};

local start = |||
  umask 077
  mkdir -p "$OPENCLAW_STATE_DIR" "$HOME/.config/op" "$HOME/.npm-global"
  if [ ! -f "$OPENCLAW_CONFIG_PATH" ]; then
    install -m 600 /etc/openclaw-bootstrap/openclaw.json "$OPENCLAW_CONFIG_PATH"
  fi
  # Refresh managed MCP servers and model providers on retained volumes without replacing user settings
  node --input-type=commonjs <<'NODE'
  const fs = require('node:fs');
  const path = process.env.OPENCLAW_CONFIG_PATH;
  const config = JSON.parse(fs.readFileSync(path, 'utf8'));
  const managed = JSON.parse(fs.readFileSync('/etc/openclaw-bootstrap/openclaw.json', 'utf8'));
  config.mcp = { ...config.mcp, servers: { ...config.mcp?.servers, ...managed.mcp.servers } };
  config.models = { ...config.models, providers: { ...config.models?.providers, ...managed.models.providers } };
  // Speech: the managed transcription model list and llm0 speech provider win, other settings are kept
  config.tools = { ...config.tools, media: { ...managed.tools.media, ...config.tools?.media, models: managed.tools.media.models } };
  config.tts = { ...managed.tts, ...config.tts, providers: { ...config.tts?.providers, ...managed.tts.providers } };
  fs.writeFileSync(path, JSON.stringify(config, null, 2) + '\n', { mode: 0o600 });
  NODE
  # Restore private permissions after fsGroup handling on the retained volume
  printf '%s\n' "$GIT_CREDENTIALS" > "$HOME/.git-credentials"
  chmod 600 "$HOME/.git-credentials"
  git config --global credential.helper store
  # Preserve the official entrypoint's retained-volume migrations after seeding
  exec node /app/docker-entrypoint.mjs node /app/openclaw.mjs gateway
|||;

// Keep health checks local rather than opening another ingress path
local probe(path) = {
  exec: { command: ['node', '-e', "fetch('http://127.0.0.1:18789/%s').then(r => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))" % path] },
  timeoutSeconds: 5,
  periodSeconds: 30,
};

{
  openclaw:
    lab.new('openclaw', image)
    + lab.withCreateNamespace()
    + lab.withNamespaceLabels({
      forgejoCreds: 'enabled',
      'pod-security.kubernetes.io/enforce': 'restricted',
      'pod-security.kubernetes.io/enforce-version': 'latest',
    })
    + lab.withImagePullSecrets(['forgejo-cluster-secret'])
    + lab.withType('StatefulSet')
    + lab.withAffinity(affinity.requireProviders(['homelab']))
    + lab.withServiceName('openclaw')
    // fsGroup leaves the volume root root:1000 2775. OpenClaw >= 2026.11.4 refuses temp/log roots under a
    // group-writable ancestor without the sticky bit, so /data got a one-off root `chmod +t` (2026-12-02).
    // OnRootMismatch keeps it; uid 1000 can't restore it, so redo it if the volume is ever recreated
    + lab.withPV('/data', { name: 'data', size: '20Gi' })
    + lab.withVpnHttp(18789, domain)
    + lab.withPodLabels({ 'mcp/enable': 'true' })
    + lab.withConfigMapMount('/etc/openclaw-bootstrap', 'openclaw-bootstrap')
    + lab.withArgs(['sh', '-ec', start])
    + lab.withSecretEnv({ OPENCLAW_GATEWAY_TOKEN: { name: authSecretName, key: 'token' } })
    // Reuse the Forgejo bot credentials previously supplied to Hermes' workspace
    + lab.withExternalSecretEnvs(
      'openclaw-git',
      {
        GIT_CREDENTIALS: 'git-credentials',
        LLM0_API_KEY: 'llm0-api-key',
        // App-only Graph credentials (Mail.ReadWrite), standard Azure Identity variable names.
        // The app must be limited to one mailbox with Exchange RBAC for Applications
        AZURE_TENANT_ID: 'm365-tenant-id',
        AZURE_CLIENT_ID: 'm365-client-id',
        AZURE_CLIENT_SECRET: 'm365-client-secret',
        // n8n Settings > Instance-level MCP > API key
        MCP_N8N_TOKEN: 'n8n-mcp-token',
      },
      { store: '1password', remoteKey: 'hermes-workspace' }
    )
    + std.foldl(
      function(acc, env) acc + lab.withExternalSecretEnvs(mcp.tokens[env][0] + '-op', { [env]: mcp.tokens[env][1] }, {
        store: '1password',
        remoteKey: mcp.tokens[env][0],
      }),
      std.objectFields(mcp.tokens),
      {},
    )
    + lab.withEnv({
      TZ: timezone,
      HOME: '/data',
      OPENCLAW_STATE_DIR: '/data/.openclaw',
      OPENCLAW_CONFIG_PATH: '/data/.openclaw/openclaw.json',
      XDG_CONFIG_HOME: '/data/.config',
      npm_config_prefix: '/data/.npm-global',
      PATH: '/data/.npm-global/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
      // Keep the image's browser cache visible after moving HOME to the PVC
      PLAYWRIGHT_BROWSERS_PATH: '/home/node/.cache/ms-playwright',
      // OpenClaw already caches bytecode, but under os.tmpdir(), which is lost on every restart.
      // It namespaces by version/build and prunes itself (512MiB/7d); the gateway main thread stays uncached upstream
      NODE_COMPILE_CACHE: '/data/.cache/node-compile-cache',

      OPENCLAW_NO_RESPAWN: '1',  // gateway restarts stay in-process to avoid killing the pod
    })
    // The image entrypoint runs `doctor --fix` (~4 min here) before the gateway listens, and the gateway's
    // startup sidecars then took over 10 min on srv1 (2026-12-02, 2026.11.13), so 10 min kept killing it mid-startup
    + lab.withStartupProbe(probe('startupz') + { periodSeconds: 10, failureThreshold: 180 })
    + lab.withReadinessProbe(probe('readyz'))
    + lab.withLivenessProbe(probe('healthz'))
    + lab.withPodSecurityContext({ seccompProfile: { type: 'RuntimeDefault' } })
    + {
      workload+: { spec+: { template+: { spec+: {
        // Existing cluster RuntimeClass, registered by envs/hermes
        runtimeClassName: 'gvisor',
        enableServiceLinks: false,
        automountServiceAccountToken: false,
      } } } },
    }
      { workload+:
      statefulSet.mapContainers(function(c) c { imagePullPolicy: 'Always' }) }
  ,

  bootstrap:
    k.core.v1.configMap.new('openclaw-bootstrap', { 'openclaw.json': std.manifestJsonEx(config, '  ') })
    + k.core.v1.configMap.metadata.withNamespace(namespace),

  tokenGenerator:
    password.new(authSecretName)
    + password.metadata.withNamespace(namespace)
    + password.spec.withLength(64)
    + password.spec.withSymbols(0)
    + password.spec.withAllowRepeat(true),

  auth:
    externalSecret.new(authSecretName)
    + externalSecret.metadata.withNamespace(namespace)
    // Avoid automatic rotation: the Gateway reads its environment at startup
    + externalSecret.spec.withRefreshPolicy('CreatedOnce')
    + externalSecret.spec.target.template.withEngineVersion('v2')
    + externalSecret.spec.target.template.withData({ token: '{{ .password }}' })
    + externalSecret.spec.withDataFrom([{
      sourceRef: {
        generatorRef: {
          apiVersion: 'generators.external-secrets.io/v1alpha1',
          kind: 'Password',
          name: authSecretName,
        },
      },
    }]),

  egress: netpol.egress('openclaw-egress', namespace, labels, {
    dnsNames: ['*'],
    cidrs: [netpol.internet],
    entities: [
      { entities: ['remote-node'], ports: [{ port: 443 }] },
    ],
    endpoints: [
      { namespace: 'cliproxyapi', labels: { 'app.kubernetes.io/name': 'cliproxyapi' }, ports: [{ port: 8317 }] },
      netpol.traefikVpn,  // git.vpn.dzerv.art resolves to Traefik's private VPN address
    ] + mcp.clientEgress.endpoints,
    fqdns: mcp.clientEgress.fqdns,
  }),

  ingress:
    cnp.new('openclaw-ingress')
    + cnp.metadata.withNamespace(namespace)
    + cnp.spec.endpointSelector.withMatchLabels(labels)
    + cnp.spec.withIngress([{
      fromEndpoints: [{ matchLabels: { [nsKey]: 'traefik', 'k8s:app.kubernetes.io/name': 'traefik' } }],
      toPorts: [{ ports: [{ port: '18789', protocol: 'TCP' }] }],
    }])
    // Deny wins over envs/network's additive allows, keeping access behind Traefik.
    // Cilium's default allowLocalhost can bypass policy for the local node; do not
    // treat this as isolation from host-network processes or node/root admins
    + cnp.spec.withIngressDeny([
      { fromEntities: ['world', 'host', 'remote-node', 'ingress', 'unmanaged', 'init', 'health', 'kube-apiserver'] },
      { fromEndpoints: [
        { matchExpressions: [{ key: nsKey, operator: 'NotIn', values: ['traefik'] }] },
        {
          matchLabels: { [nsKey]: 'traefik' },
          matchExpressions: [{ key: 'k8s:app.kubernetes.io/name', operator: 'NotIn', values: ['traefik'] }],
        },
      ] },
    ]),
}
