local externalSecrets = import 'external-secrets.libsonnet';
local affinity = import 'helpers/affinity.libsonnet';
local magicentryHelper = import 'helpers/magicentry.libsonnet';
local lab = import 'labsonnet/main.libsonnet';

local externalSecret = externalSecrets.nogroup.v1.externalSecret;

local traefik(sectionName='websecure') = {
  name: 'traefik-gateway',
  namespace: 'traefik',
  sectionName: sectionName,
};

local routeNameFor(name, prefix, port) =
  if name != null then name else '%s-%d' % [prefix, port];

local ipFilteringMiddleware(name, cidrs=null) = {
  apiVersion: 'traefik.io/v1alpha1',
  kind: 'Middleware',
  metadata: { name: name },
  spec: {
    ipAllowList: {
      sourceRange: if cidrs != null then cidrs else ['10.50.50.0/24'],
    },
  },
};

local commonHttpOptions(port, fqdn, name=null, matches=null, prefix='common', middleware=[], sectionName='websecure') =
  local routeName = routeNameFor(name, prefix, port);
  {
    port: port,
    name: routeName,
    httpRoute: {
      [if fqdn != null then 'fqdn']: fqdn,

      gateway: traefik(sectionName),
      annotations: { 'cert-manager.io/cluster-issuer': 'letsencrypt' },

      // https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/gateway-api/#using-traefik-middleware-as-httproute-filter
      filters: std.map(
        function(m) {
          type: 'ExtensionRef',
          extensionRef: {
            group: 'traefik.io',
            kind: 'Middleware',
            name: m,
          },
        },
        middleware
      ),
    } + (if matches != null then { matches: matches } else {}),
  };

lab {
  new(name, image, ghcr=false)::
    lab.new(name, image)
    + (if std.startsWith(image, 'ghcr.io/dzervas/') || ghcr then (
         lab.withNamespaceLabels({ ghcrCreds: 'enabled' })
         + lab.withImagePullSecrets(['ghcr-cluster-secret'])
       ) else {})
  ,

  // TODO: This is shitty
  withPublicHttp(port, fqdn, name=null, matches=null)::
    lab.withPort(commonHttpOptions(port, fqdn, name, matches, 'http', [])),
  withPublicTCP(port, sectionName, name=null)::
    local routeName = routeNameFor(name, 'tcp', port);
    lab.withPort({
      port: port,
      name: routeName,
      tcpRoute: { gateway: traefik(sectionName) },
    }) + {
      // The cluster serves TCPRoute v1; labsonnet's builder still emits v1alpha2
      routing+: {
        [routeName]+: { apiVersion: 'gateway.networking.k8s.io/v1' },
      },
    },

  // magicentry: { name: 'Display Name', realms: 'admin' } to gate the route behind magicentry
  withVpnHttp(port, fqdn, cidrs=null, name=null, magicentry=null)::
    local rn = routeNameFor(name, 'vpn', port);
    local middleware =
      (if cidrs != null then [rn] else [])
      + (if magicentry != null then ['magicentry-' + rn] else []);
    lab.withPort(
      commonHttpOptions(port, fqdn, name, null, 'vpn', middleware, 'websecure-vpn')
    )
    + (if cidrs != null then { ['ipfilter-' + rn]: ipFilteringMiddleware(rn, cidrs) } else {})
    + (if magicentry != null then {
         ['magicentry-' + rn]: magicentryHelper.middleware('magicentry-' + rn),
         service+: {
           metadata+: {
             labels+: magicentryHelper.serviceLabels,
             annotations+: magicentryHelper.serviceAnnotations(magicentry.name, fqdn, magicentry.realms),
           },
         },
       } else {}),

  withOpEnvs(envs, name=null)::
    local secName = if name != null then name else $._name;
    lab.withExternalSecretEnvs(secName + '-op', envs, { store: '1password', remoteKey: secName }),

  // TODO: this is not done
  withRandomEnv(env, name=null)::
    local secName = if name != null then name else $._name;
    externalSecret.new(secName + '-gen')
    + externalSecret.spec.secretStoreRef.withKind('ClusterGenerator')
    + externalSecret.spec.secretStoreRef.withName('password')
    + externalSecret.spec.target.template.withData({ [env]: '{{ .password }}' })
    + externalSecret.spec.withDataFrom([{
      sourceRef: {
        generatorRef: {
          apiVersion: 'generators.external-secrets.io/v1alpha1',
          kind: 'ClusterGenerator',
          name: 'password',
        },
      },
    }]),

  withAffinityPreferHomelab()::
    lab.withAffinity(affinity.preferHomelab),
  withAffinityAvoidHomelab()::
    lab.withAffinity(affinity.avoidHomelab),
}
