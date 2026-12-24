# Incident: gr0 etcd storage stalls and Longhorn catch-up loop (2026-12-23–25)

## Summary

`gr0` stopped serving its Kubernetes API on December 23 at approximately **23:46 UTC**. The strongest evidence for the trigger is three seconds-long etcd WAL syncs on `gr0` in the preceding minutes, followed by API-server timeouts against local etcd. `gr0` runs on a provider Ceph backend known to have storage problems. The logs show the stalls inside the guest, but do not distinguish a Ceph-side incident from contention on the guest's shared virtual disk, or identify a failed physical device.

The reason recovery failed is separately verified: while `gr0` was `NotReady`, its still-running Longhorn manager kept reclaiming objects that healthy managers took over. The extra writes kept `gr0` falling back to full Raft snapshots. **Pausing only that manager broke the loop**: the hot keys stopped changing, etcd caught up, and the API server recovered. The manager was resumed after `gr0` returned `Ready`; the high write rate did not return in the post-recovery sample. No FRA member was restarted or defragmented.

## Timeline (UTC)

| Time | Evidence |
| --- | --- |
| Dec 23 23:42:33, 23:45:04, 23:45:59 | VictoriaLogs retained `slow fdatasync` warnings from `etcd-gr0`'s WAL: **1.665 s, 3.903 s, and 1.286 s**. |
| Dec 23 23:46:52–54 | `kube-apiserver-gr0` logged etcd request timeouts; the local RKE2 journal then recorded `127.0.0.1:6443: connection refused`. No kernel disk error was recorded in the onset window checked. |
| Dec 23 23:47:08 | VictoriaLogs recorded the first full Raft snapshot received after the API failure in the queried window. |
| Dec 25 13:42 | `gr0` was `NotReady`, **11,884 entries behind** `fra0`, and failed the etcd health check. `fra0` and `fra1` still served quorum. |
| Dec 25 ~14:03–14:19 | A reboot briefly restored `gr0` to `Ready` and aligned Raft indexes. The outage recurred; Kubernetes recorded `NodeStatusUnknown` at **14:19:13**. This transition was not the start of the original incident. |
| Dec 25 19:59–20:06 | On recurrence, `gr0` was **14,720 entries behind** in one sample. `fra0` sent repeated ~296 MB snapshots in ~103–110 s, and logged a full Raft append send buffer before starting the next transfer. Successive snapshot indexes advanced by ~10,000–11,000 entries. |
| Dec 25 20:22–20:24 | The operator paused the `gr0` Longhorn manager. Etcd writes dropped from **596 to 143 per 10 s**; Longhorn writes dropped from **513 to 26**. The four hot keys disappeared from the sample. Once the in-flight snapshot completed, `gr0` closed to two Raft entries behind and passed `endpoint health`. |
| Dec 25 20:26–20:28 | `gr0`'s local `/readyz` returned `ok`, Kubernetes reported `Ready`, and the operator resumed the manager. All three etcd endpoints passed; `gr0` was two entries behind, and writes stayed near **16/s** in the post-resume sample. |

## Impact

- The control plane retained etcd quorum on `fra0` and `fra1`, but had no spare healthy member during the outage. `srv1` was Kubernetes `Ready` during triage but had intermittent Longhorn readiness failures; no shared trigger was established.
- VictoriaMetrics was pinned to `gr0` and was unable to run while the node was down. It returned HTTP 503; after the final recovery its Longhorn volume became attached and healthy, but the pod was still `ContainerCreating` and HTTP still returned 503 at the last service check.
- Grafana was blocked by a faulted Longhorn volume. PostgreSQL `shared-2` and AFFiNE volumes also remained faulted after `gr0` recovered. Data loss was not assessed.
- VictoriaLogs was separate from VictoriaMetrics and ran on the Oracle nodes. Direct queries found both `gr0` etcd and API-server logs around onset and more `gr0` etcd logs during the outage. This does not establish uninterrupted collection.

## Why it stayed down

The four hot Longhorn objects were two replicas (`pvc-6722b0ef…-r-1c217082` and `pvc-28cec55e…-r-0c972144`), `instance-manager-9abf024e911afc94942355b7cfec21e5`, and `nodes/gr0`. They were the same four hot keys identified on [December 3](INCIDENT-2026-12-03-gr0-etcd-snapshot-loop.md). `gr0` logged taking ownership back from `fra0` or `fra1` and repeatedly trying to recreate its failed instance-manager pod. Longhorn accounted for **86%** of etcd writes in the pre-pause sample. With that churn removed, the next snapshot left a small enough gap for incremental replication.

The snapshot path also limited recovery: a single ~296 MB transfer took ~103 s (~23 Mbit/s), while two concurrent etcd TCP flows later carried ~44 Mbit/s together. During sampling, those flows were retransmitting and limited by their congestion windows, not the receiver's advertised window. No unrelated bulk sender was identified. The measurements do not establish a provider bandwidth cap, prove where packets were lost or reordered, or implicate the network as the initial trigger.

## Recovery and follow-up

- If this recurs, confirm quorum and sample the hot etcd **key names only**, without printing values. Check that `gr0` has no active Longhorn volume attachments and that its instance-manager reports no active engines or replicas before considering a bounded pause of **only** the `gr0` Longhorn manager. Do not pause etcd, RKE2, or the instance manager. Verify the write rate drops, Raft converges, and the node becomes `Ready`; resume the manager and verify again. If the pause has no measurable effect, undo it rather than extending it blindly.
- Move the etcd voting role off unreliable Ceph-backed storage. Keep the primary incident log copy on independent storage. Any reuse of `gr0`/`gr1` for telemetry needs a separate, healthy copy and a real ingest plus cold-query trial before cutover.
- If investigating the storage trigger with the provider, use **Dec 23 23:42–23:47 UTC**, not the later Raft catch-up window. If investigating the transfer bottleneck, compare public and WireGuard single-stream throughput and retransmits after recovery, not while etcd is sending snapshots.
