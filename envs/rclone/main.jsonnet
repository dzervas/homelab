local externalSecrets = import 'external-secrets.libsonnet';
local k = import 'k.libsonnet';
local lab = import 'labsonnet.libsonnet';

local externalSecret = externalSecrets.nogroup.v1.externalSecret;
local networkPolicy = k.networking.v1.networkPolicy;

local namespace = 'rclone';

{
  // In rclone.conf, hetzner-longhorn-crypt wraps the hetzner-longhorn WebDAV remote
  // Keep the old s3 remote until backup migration and restore are verified
  rcloneRC:
    lab.new('rclone-rc', 'rclone/rclone')
    + lab.withNamespace(namespace)
    + lab.withCreateNamespace()
    + lab.withType('StatefulSet')
    + lab.withPodAnnotations({ 'descheduler.alpha.kubernetes.io/prefer-no-eviction': 'true' })
    + lab.withPort({ name: 's3', port: 9000 })
    + lab.withSecretMount('/secret', 'rclone-secrets-op')
    + lab.withSecretEnv({
      RCLONE_AUTH_KEY: { name: 'rclone-secrets-op', key: 's3-longhorn-auth-key' },
    })
    + lab.withArgs([
      'serve',
      's3',
      'hetzner-longhorn-crypt:',
      '--addr=:9000',
      '--vfs-cache-mode=off',
      '--config=/secret/rclone.conf',
      '--cache-dir=/tmp/.rclone',
      '--temp-dir=/tmp',
    ]),

  s3NetworkPolicy:
    networkPolicy.new('longhorn-s3')
    + networkPolicy.spec.podSelector.withMatchLabels({ app: 'rclone-rc' })
    + networkPolicy.spec.withPolicyTypes(['Ingress'])
    + networkPolicy.spec.withIngress([{
      from: [{
        namespaceSelector: { matchLabels: { 'kubernetes.io/metadata.name': 'longhorn-system' } },
      }],
      ports: [{ protocol: 'TCP', port: 9000 }],
    }]),

  secret:
    externalSecret.new('rclone-secrets-op')
    + externalSecret.spec.secretStoreRef.withKind('ClusterSecretStore')
    + externalSecret.spec.secretStoreRef.withName('1password')
    + externalSecret.spec.withDataFrom([{ extract: { key: 'rclone' } }])
    // S3 auth pairs cannot contain commas; CSV-quote the pair to preserve password quotes
    + externalSecret.spec.target.template.withMergePolicy('Replace')
    + externalSecret.spec.target.template.withData({
      'rclone.conf': '{{ index . "rclone.conf" }}',
      's3-longhorn-auth-key': '"longhorn,{{ index . "s3-longhorn-pass" | replace `"` `""` }}"',
    }),
}
