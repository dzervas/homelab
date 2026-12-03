local magicentry = import 'helpers/magicentry.libsonnet';

{
  magicentry: magicentry.middleware('magicentry'),

  mtls: {
    apiVersion: 'traefik.io/v1alpha1',
    kind: 'TLSOption',
    metadata: { name: 'mtls' },
    spec: {
      clientAuth: {
        secretNames: ['client-ca'],
        clientAuthType: 'RequireAndVerifyClientCert',
      },
    },
  },

  // mtls without HTTP/2, for systemd-journal-upload (envs/victoriametrics telemetry ingress). Over h2, libcurl
  // can offer its read callback a buffer shorter than a journal entry's __CURSOR= line, and journal-upload
  // then aborts the upload ("Buffer space is too small to write entry.", systemd/systemd#39166, open)
  mtlsHttp1: self.mtls {
    metadata: { name: 'mtls-http1' },
    spec+: { alpnProtocols: ['http/1.1'] },
  },
}
