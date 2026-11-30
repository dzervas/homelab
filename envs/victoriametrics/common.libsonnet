{
  namespace: 'victoriametrics',

  vmsingleUrl: 'http://vmsingle-victoriametrics.victoriametrics.svc.cluster.local.:8428',
  vlsingleUrl: 'http://vlsingle-victoriametrics.victoriametrics.svc.cluster.local.:9428',

  // Since v1.156 enterprise components only need the ESA accepted (-eula), no license key
  // The chart only appends -enterprise to the tag when a (deprecated) license key is set
  enterprise(version):: {
    image: { tag: version + '-enterprise' },
    license: { acceptEULA: true },
  },
}
