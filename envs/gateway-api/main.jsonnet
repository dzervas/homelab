local manifests = [
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_backendtlspolicies.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_gatewayclasses.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_gateways.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_grpcroutes.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_httproutes.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_listenersets.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_referencegrants.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_tlsroutes.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/standard/gateway.networking.k8s.io_vap_safeupgrades.yaml',
  // Keep the existing experimental TCP/UDP channel so v1alpha2 clients still work
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/experimental/gateway.networking.k8s.io_tcproutes.yaml',
  importstr 'github.com/kubernetes-sigs/gateway-api/config/crd/experimental/gateway.networking.k8s.io_udproutes.yaml',
];

local documents(manifest) =
  local parsed = std.parseYaml(manifest);
  if std.isArray(parsed) then parsed else [parsed];

{
  [resource.kind + '/' + resource.metadata.name]: resource
  for manifest in manifests
  for resource in documents(manifest)
  if resource != null
}
