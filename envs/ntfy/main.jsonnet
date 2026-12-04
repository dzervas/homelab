local externalSecrets = import 'external-secrets.libsonnet';
local netpol = import 'helpers/netpol.libsonnet';
local timezone = import 'helpers/timezone.libsonnet';
local k = import 'k.libsonnet';
local lab = import 'labsonnet.libsonnet';

local password = externalSecrets.generators.v1alpha1.password;
local externalSecret = externalSecrets.nogroup.v1.externalSecret;
local esPushSecret = externalSecrets.nogroup.v1alpha1.pushSecret;
local clusterSecretStore = externalSecrets.nogroup.v1.clusterSecretStore;
local serviceAccount = k.core.v1.serviceAccount;
local role = k.rbac.v1.role;
local roleBinding = k.rbac.v1.roleBinding;

local namespace = 'ntfy';
local domain = 'ntfy.vpn.dzerv.art';
local users = [
  { name: 'dzervas', access: ['openclaw:ro', 'forgejo:ro', 'alerts:ro', 'desktop:ro'] },
  { name: 'desktop', access: ['desktop:wo', 'alerts:ro', 'forgejo:ro', 'openclaw:ro'] },
  { name: 'openclaw', access: ['openclaw:wo'] },
  { name: 'forgejo', access: ['forgejo:wo'] },
  // envs/victoriametrics vmalertmanager
  { name: 'alertmanager', access: ['alerts:wo'] },
];

// Lets ESO in consumerNamespace copy only ntfy-<user>-auth, through a reader that can get nothing else
local authShare(user, consumerNamespace) = {
  local reader = 'ntfy-%s-auth-reader' % user,
  local secret = 'ntfy-%s-auth' % user,

  serviceAccount:
    serviceAccount.new(reader)
    + serviceAccount.withAutomountServiceAccountToken(false),

  role:
    role.new(reader)
    + role.withRules([
      { apiGroups: [''], resources: ['secrets'], resourceNames: [secret], verbs: ['get'] },
      { apiGroups: ['authorization.k8s.io'], resources: ['selfsubjectrulesreviews'], verbs: ['create'] },
    ]),

  roleBinding:
    roleBinding.new(reader)
    + roleBinding.roleRef.withApiGroup('rbac.authorization.k8s.io')
    + roleBinding.roleRef.withKind('Role')
    + roleBinding.roleRef.withName(reader)
    + roleBinding.withSubjects([{ kind: 'ServiceAccount', name: reader, namespace: namespace }]),

  store:
    clusterSecretStore.new(secret)
    + { spec+: { conditions: [{ namespaces: [consumerNamespace] }] } }
    + clusterSecretStore.spec.provider.kubernetes.withRemoteNamespace(namespace)
    + clusterSecretStore.spec.provider.kubernetes.server.withUrl('https://kubernetes.default.svc')
    + clusterSecretStore.spec.provider.kubernetes.server.caProvider.withType('ConfigMap')
    + clusterSecretStore.spec.provider.kubernetes.server.caProvider.withName('kube-root-ca.crt')
    + clusterSecretStore.spec.provider.kubernetes.server.caProvider.withKey('ca.crt')
    + clusterSecretStore.spec.provider.kubernetes.server.caProvider.withNamespace(namespace)
    + clusterSecretStore.spec.provider.kubernetes.auth.serviceAccount.withName(reader)
    + clusterSecretStore.spec.provider.kubernetes.auth.serviceAccount.withNamespace(namespace),
};

{
  // Upstream only lists third-party Helm charts: https://docs.ntfy.sh/install/#helm
  ntfy:
    lab.new('ntfy', 'binwiederhier/ntfy')
    + lab.withCreateNamespace()
    + lab.withType('StatefulSet')
    + lab.withArgs(['serve'])
    + lab.withPV('/var/lib/ntfy', { name: 'data', size: '1Gi' })
    + lab.withConfigMapMount('/etc/ntfy/templates', 'ntfy-templates')
    + lab.withVpnHttp(8080, domain)
    + lab.withSecretEnv({
      ['NTFY_USER_%d' % i]: { name: 'ntfy-' + users[i].name + '-auth', key: 'user' }
      for i in std.range(0, std.length(users) - 1)
    } + {
      ['NTFY_TOKEN_%d' % i]: { name: 'ntfy-' + users[i].name + '-auth', key: 'auth-token' }
      for i in std.range(0, std.length(users) - 1)
    })
    // labsonnet puts secret envs first, so Kubernetes expands these references
    + lab.withEnv({
      NTFY_BASE_URL: 'https://' + domain,
      NTFY_LISTEN_HTTP: ':8080',
      NTFY_BEHIND_PROXY: 'true',
      NTFY_CACHE_FILE: '/var/lib/ntfy/cache.db',
      NTFY_AUTH_FILE: '/var/lib/ntfy/user.db',
      NTFY_AUTH_DEFAULT_ACCESS: 'deny-all',
      NTFY_AUTH_USERS: std.join(',', ['$(NTFY_USER_%d)' % i for i in std.range(0, std.length(users) - 1)]),
      NTFY_AUTH_TOKENS: std.join(',', ['$(NTFY_TOKEN_%d)' % i for i in std.range(0, std.length(users) - 1)]),
      NTFY_AUTH_ACCESS: std.join(',', [user.name + ':' + access for user in users for access in user.access]),
      NTFY_ENABLE_LOGIN: 'true',
      TZ: timezone,
    }),

  templates:
    k.core.v1.configMap.new('ntfy-templates', {
      'forgejo.yml': std.manifestYamlDoc({
        title: |||
          {{- if .pull_request -}}
          🔧 PR {{ .action }}: {{ .pull_request.title }}
          {{- else if .release -}}
          🚀 Release {{ .action }}: {{ .release.tag_name }}
          {{- else if .package -}}
          📦 Package {{ .action }}: `{{ .package.name }}:{{ .package.version }}`!
          {{- else if .run -}}
          {{ if eq .action "failure" -}}💥 {{ else if eq .action "recover" -}}🔁 {{ else if eq .action "success" -}}✅ {{ end -}}
          CI {{ if eq .action "failure" }}Failure{{ else if eq .action "recover" }}Recovery{{ else if eq .action "success" }}Success{{ end }}: {{ .run.title }}
          {{- end }}
        |||,
        message: |||
          {{- if .pull_request -}}
          {{ .pull_request.html_url }}
          {{- else if .release -}}
          {{ .release.html_url }}
          {{- else if .package -}}
          {{ .package.html_url }}
          {{- else if .run -}}
          {{ .run.html_url }}
          {{- end }}
        |||,
        priority: '{{ if eq .action "failure" }}4{{ else }}3{{ end }}',
      }),

      // Overrides ntfy's built-in alertmanager template. vmalertmanager groups by severity and caps
      // max_alerts, so commonLabels.severity is set and the message stays under ntfy's 4096 bytes
      'alertmanager.yml': std.manifestYamlDoc({
        title: |||-
          {{- $severity := .commonLabels.severity | default "" -}}
          {{- if eq .status "resolved" }}✅
          {{- else if eq $severity "critical" }}🔥
          {{- else if eq $severity "warning" }}⚠️
          {{- else }}ℹ️{{ end }} {{ .groupLabels.alertname | default "Alerts" }}
          {{- with .commonLabels.namespace }} in {{ . }}{{ end }}
          {{- if gt (len .alerts) 1 }} ({{ len .alerts }}){{ end }}
        |||,
        // One line per alert; details are a tap away (click in envs/victoriametrics' webhook URL)
        // Upstream summaries name targets by instance, which for pods is just their IP:port, and
        // generic ones ("An API server instance is unreachable.") name none, so alerts look identical
        message: |||
          {{- range .alerts }}
          {{- $summary := coalesce .annotations.summary .labels.alertname }}
          {{- /* On kube-state-metrics alerts about non-pods, pod is the exporter itself */}}
          {{- $pod := .labels.pod }}
          {{- if eq (.labels.container | default "") "kube-state-metrics" }}{{ $pod = "" }}{{ end }}
          {{- if and .labels.instance $pod }}
          {{- $summary = replace .labels.instance $pod $summary }}
          {{- end }}
          {{- $target := coalesce .labels.job_name .labels.cronjob .labels.deployment .labels.statefulset .labels.daemonset .labels.persistentvolumeclaim $pod .labels.node .labels.instance "" }}
          {{- if and $target (not (contains $target $summary)) }}
          {{- $summary = printf "%s (%s)" $summary $target }}
          {{- end }}
          {{ if eq .status "firing" }}🔴{{ else }}🟢{{ end }} {{ $summary }}
          {{- end }}
          {{- if .truncatedAlerts }}
          …and {{ .truncatedAlerts }} more
          {{- end }}
        |||,
        // Only critical (something is down or about to lose data) interrupts: warning notifies
        // normally, info silently, and resolved lands under the fold
        priority: |||-
          {{- $severity := .commonLabels.severity | default "" -}}
          {{- if eq .status "resolved" }}1
          {{- else if eq $severity "critical" }}5
          {{- else if eq $severity "warning" }}3
          {{- else }}2{{ end }}
        |||,
      }),
    }),

  // ntfy requires tk_ plus exactly 29 alphanumeric characters
  tokenGenerator:
    password.new('ntfy-token')
    + password.spec.withLength(29)
    + password.spec.withSymbols(0)
    + password.spec.withAllowRepeat(true),

  auth: {
    [user.name]:
      externalSecret.new('ntfy-' + user.name + '-auth')
      // No automatic rotation: both ntfy and Hermes consume credentials at startup
      + externalSecret.spec.withRefreshPolicy('CreatedOnce')
      + externalSecret.spec.target.template.withEngineVersion('v2')
      + externalSecret.spec.target.template.withData({
        password: '{{ .password }}',
        token: 'tk_{{ .password }}',
        user: '%s:{{ .password | bcrypt }}:user' % user.name,
        'auth-token': '%s:tk_{{ .password }}:%s' % [user.name, user.name],
      })
      + externalSecret.spec.withDataFrom([{
        sourceRef: {
          generatorRef: {
            apiVersion: 'generators.external-secrets.io/v1alpha1',
            kind: 'Password',
            name: 'ntfy-token',
          },
        },
      }])
    for user in users
  },

  dzervasSecret:
    esPushSecret.new('ntfy-dzervas')
    + esPushSecret.spec.withDeletionPolicy('None')
    + esPushSecret.spec.withSecretStoreRefs([
      esPushSecret.spec.secretStoreRefs.withKind('ClusterSecretStore')
      + esPushSecret.spec.secretStoreRefs.withName('1password'),
    ])
    + esPushSecret.spec.selector.secret.withName('ntfy-dzervas-auth')
    + esPushSecret.spec.withData([
      esPushSecret.spec.data.match.withSecretKey('password')
      + esPushSecret.spec.data.match.remoteRef.withRemoteKey('zzz-ntfy-dzervas')
      + esPushSecret.spec.data.match.remoteRef.withProperty('password'),
    ]),

  // ESO copies only these credentials across namespaces; no access to the readers' tokens
  hermesAuthShare: authShare('hermes', 'hermes'),
  alertmanagerAuthShare: authShare('alertmanager', 'victoriametrics'),

  ingress: netpol.onlyFromNamespaces('ntfy-ingress', namespace, { 'app.kubernetes.io/name': 'ntfy' }, ['traefik'], [
    {
      fromEndpoints: [{ matchLabels: { 'k8s:io.kubernetes.pod.namespace': 'hermes', 'app.kubernetes.io/name': 'hermes' } }],
      toPorts: [{ ports: [{ port: '8080', protocol: 'TCP' }] }],
    },
    {
      fromEndpoints: [{ matchLabels: { 'k8s:io.kubernetes.pod.namespace': 'forgejo', 'app.kubernetes.io/name': 'forgejo' } }],
      toPorts: [{ ports: [{ port: '8080', protocol: 'TCP' }] }],
    },
    {
      fromEndpoints: [{ matchLabels: { 'k8s:io.kubernetes.pod.namespace': 'victoriametrics', 'app.kubernetes.io/name': 'vmalertmanager' } }],
      toPorts: [{ ports: [{ port: '8080', protocol: 'TCP' }] }],
    },
  ]),

  egress: netpol.egress('ntfy-egress', namespace, { 'app.kubernetes.io/name': 'ntfy' }, { dns: false }),
}
