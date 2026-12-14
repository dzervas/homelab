local cilium = import 'cilium.libsonnet';
local k = import 'k.libsonnet';

local ciliumPolicy = cilium.cilium.v2.ciliumNetworkPolicy;
local endpointSlice = k.discovery.v1.endpointSlice;
local service = k.core.v1.service;
local name = 'harmonia';
// The job namespace admits only agent-created Services
local cacheNamespace = 'forgejo';
local jobNamespace = 'woodpecker';
local port = 5000;

// Harmonia runs on the hosts, not in Pods. Keep these endpoints in sync with flake.nix.
local nodeIPs = {
  fra0: '10.20.30.200',
  fra1: '10.20.30.201',
  gr0: '10.20.30.100',
  srv0: '10.20.30.150',
  srv1: '10.20.30.151',
};

{
  service:
    service.newWithoutSelector(name)
    + service.metadata.withNamespace(cacheNamespace)
    + service.spec.withPorts([{ name: 'http', port: port, protocol: 'TCP' }])
    + service.spec.withInternalTrafficPolicy('Local'),

  endpoints:
    endpointSlice.new(name)
    + endpointSlice.metadata.withNamespace(cacheNamespace)
    + endpointSlice.metadata.withLabels({
      'endpointslice.kubernetes.io/managed-by': 'homelab.dzerv.art',
      'kubernetes.io/service-name': name,
    })
    + endpointSlice.withAddressType('IPv4')
    + endpointSlice.withPorts([{ name: 'http', port: port, protocol: 'TCP' }])
    + endpointSlice.withEndpoints([
      { addresses: [nodeIPs[node]], nodeName: node }
      for node in std.objectFields(nodeIPs)
    ]),

  jobEgress:
    ciliumPolicy.new('woodpecker-harmonia')
    + ciliumPolicy.metadata.withNamespace(jobNamespace)
    + ciliumPolicy.spec.endpointSelector.withMatchLabels({})
    + ciliumPolicy.spec.withEgress([{
      toEntities: ['host'],
      toPorts: [{ ports: [{ port: std.toString(port), protocol: 'TCP' }] }],
    }]),
}
