# Incident: gr0 down ~16.5h, etcd snapshot catch-up loop fed by Longhorn ownership ping-pong (2026-12-03)

## TL;DR
gr0 (control-plane + etcd + Longhorn storage) was NotReady from **2026-12-03 01:27 to
~18:04 EET**. Its etcd member could never catch up with the leader. Every catch-up was a
full **400 MB** DB snapshot (only ~115-165 MB live, the rest fragmentation) that took
~2.5 min to reach gr0 (~2.7 MB/s). In that time the cluster committed ~10k raft
entries, more than the leader keeps for catch-up, so it had to send yet another
snapshot. gr0's etcd never served a request, so its kube-apiserver never became ready,
and rke2-server restarted every ~15 min (64 times).

The write rate that kept outrunning gr0 came mostly from **Longhorn itself**. gr0's
`longhorn-manager` kept running while gr0's kubelet was dead and kept re-claiming gr0's
Longhorn objects, while a manager on a healthy node took them back. That was ~40
writes/s, **~85% of all etcd writes**. It was a loop that sustained itself: gr0 down ->
ownership ping-pong -> high write rate -> gr0 can't catch up -> gr0 stays down.

**Fix:** `etcdctl defrag` on fra1, then (after moving leadership off it) on fra0. The
snapshot shrank to ~160 MB, gr0 caught up within a minute, the apiserver came up, gr0
went Ready, and the ping-pong stopped (writes ~50/s -> ~10/s).

**Still unknown:** the snapshot loop had been running since **at least 2026-12-02 16:55**
without taking gr0 down. What tipped it over at ~01:22 is not established.

## Environment
- Control plane: fra0, fra1 (arm64), gr0 (amd64, GRNET VM), rke2 `v1.37.2+rke2r1`,
  etcd `3.7.1`. Workers srv0, srv1 (home, behind cellular).
- etcd members: fra0 `eaac5181acade291` (10.20.30.200, leader during the incident),
  fra1 `ea05980164693d3b` (10.20.30.201), gr0 `481bd6590561bd97` (10.20.30.100).
- etcd `snapshot-count` 10000; snapshot catch-up entries at the default (5000).
- See also the OPEN note at the top of `nixos/hosts/gr0.nix` (etcd fsync stalls). That is
  a related but separate problem: this incident shows only a handful of slow fdatasync
  warnings.

## Impact
- gr0 NotReady ~16.5h. Its pods were stuck `Terminating`, and etcd ran with only 2 of
  3 members able to serve.
- Longhorn instance manager on gr0 in `error`. Volumes with replicas on gr0 were
  degraded or faulted. `pvc-6722b0ef` (VictoriaMetrics `vmsingle`) was **faulted**, so
  on-prem metrics were down (`vmsingle` stuck `ContainerCreating`, `FailedAttachVolume:
  volume is faulted`) until gr0 returned. Whether metrics from that window were lost
  was not checked.
- A Longhorn-backed ext4 (`sda`, mounted on gr0 at 01:20:14) was force-shut down at
  01:26:37 (`device offline`, JBD2 I/O errors).

## Timeline (EET, UTC+2)
| Time | Event |
| --- | --- |
| ≤ 12-02 16:55 | etcd-gr0 already receiving a full DB snapshot from the leader every ~3 min (82 per ~4h log file). Node stayed up. |
| 12-03 01:22:41 | Last kubelet heartbeat from gr0. |
| 01:26:37 | Longhorn ext4 `sda` on gr0 shut down, device offline. |
| 01:26:40 | rke2: `Failed to renew lease ... lock=kube-system/rke2-etcd`. |
| 01:27:10 | rke2: `fatal msg="leaderelection lost for rke2-etcd"`, rke2-server exits. Node goes NodeStatusUnknown. |
| 01:27 to 17:01 | rke2-server restart loop, about every 15 min. Each start: etcd-gr0 `alarm list ... request timed out` -> apiserver `/readyz` `[-]etcd failed` -> `failed to wait for API server to become ready` -> exit (`Failed with result 'protocol'`). |
| ~17:00 | Investigation: etcd-gr0 has received 76 snapshots in ~3.5h. fra0 logs 2058 `dropped internal Raft message since sending buffer is full` (to gr0) in 20 min. |
| 17:5x | etcd watch shows Longhorn ownership ping-pong on 4 gr0 objects is ~85% of writes. |
| 17:59:56 | `etcdctl defrag` fra1: 352 MB -> 153 MB, took 27 s. |
| ~18:01 | `etcdctl move-leader` fra0 -> fra1, then defrag fra0: 400 MB -> 161 MB, took 35 s. |
| ~18:02 | etcd-gr0 at the same raft/applied index as the others. |
| ~18:04 | rke2-server active, gr0 `Ready`. `vmsingle` running again by ~18:03. |

## Root cause (mechanism)
1. **Oversized snapshot.** etcd had not been defragmented in a long time: DB 352-400 MB
   with only ~115-165 MB in use (54-68% free pages). Raft snapshots ship the whole bbolt
   file, so gr0 got 400 MB every time.
2. **Slow link to gr0.** fra0 -> gr0 snapshot transfers took ~2.5 min (~2.7 MB/s). fra0
   logged `snapshotting taking too long to transfer` and `skip compaction since there is
   an inflight snapshot`.
3. **Write rate above catch-up headroom.** The leader triggered a snapshot every ~2.5
   min (10k entries; e.g. 15:02:56, 15:05:26, 15:08:04) and keeps only 5000 entries
   after it for slow followers. When gr0 finished restoring, the entries after its
   snapshot index had already been compacted, so the leader sent another snapshot.
   During the transfer, ordinary MsgApp to gr0 were dropped (send buffer full).
4. **gr0 never serves.** gr0's etcd was always between snapshots, so linearizable requests
   (`Maintenance/Alarm` from rke2, apiserver etcd readiness) timed out after 15 s.
   rke2 gives up on the apiserver after ~15 min and exits, and systemd restarts it.
5. **Amplifier: Longhorn ownership ping-pong.** With gr0's kubelet down, its containers
   kept running, including `longhorn-manager-xcsh9`. That manager kept claiming gr0's
   objects (`Replica got new owner gr0`, `Instance Manager got new owner gr0`), and
   because gr0 was NotReady a manager on another node claimed them back. In 30 s of etcd
   watch on fra0:

   | Object | Writes / 30 s |
   | --- | --- |
   | `replicas/pvc-6722b0ef-…-r-1c217082` (vmsingle) | 354 |
   | `instancemanagers/instance-manager-9abf024e…` (gr0) | 353 |
   | `replicas/pvc-28cec55e-…-r-0c972144` | 347 |
   | `nodes/gr0` | 340 |

   Over 60 s, all Longhorn keys were 2529 of ~3000 writes. gr0's manager also logged a
   loop of `Instance manager pod ... is deleted or not running, recreating the pod` /
   `Skipping pod creation ... backoff of 2m0s`.

### Unexplained / not verified
- **Why 01:22.** The snapshot loop had been running since at least 12-02 16:55, yet the
  apiserver on gr0 was serving until about 01:22. How it was working before, and what
  changed, was not determined. The `sda` shutdown at 01:26:37 looks like a consequence
  (Longhorn volume dropped when gr0 lost the control plane), not the trigger.
- Whether the ping-pong started before 01:22 (and caused the trigger) or only after
  gr0's kubelet died was not checked.
- The fra0 -> gr0 throughput (~2.7 MB/s) was not measured directly; it is inferred from
  snapshot send/receive timestamps.

## What fixed it
```sh
# on fra0 (ssh root@152.70.165.139). etcdctl env (certs, ETCDCTL_ENDPOINTS) is preset;
# override endpoints via the env var, NOT --endpoints (fatal "conflicting environment
# variable").
ETCDCTL_ENDPOINTS=https://10.20.30.201:2379 etcdctl defrag --command-timeout=120s   # follower first
ETCDCTL_ENDPOINTS=https://10.20.30.200:2379 etcdctl move-leader ea05980164693d3b     # leader off fra0
ETCDCTL_ENDPOINTS=https://10.20.30.200:2379 etcdctl defrag --command-timeout=120s
ETCDCTL_ENDPOINTS=https://10.20.30.200:2379,https://10.20.30.201:2379,https://10.20.30.100:2379 \
  etcdctl endpoint status -w table
```
Each defrag blocks that member for ~30 s. With gr0 not voting usefully, quorum relied on
fra0 + fra1, so expect short API write stalls. gr0 was not defragged: it receives a
fresh compacted snapshot from the leader anyway.

## DO / DON'T
- **DO** check `etcdctl endpoint status` first when a control-plane node's apiserver
  fails `[-]etcd failed`. Look at DB SIZE vs IN USE and whether the member's RAFT INDEX
  keeps falling behind.
- **DO** look for `receiving database snapshot` repeating in the member's etcd log
  (`/var/log/pods/kube-system_etcd-<node>_*/etcd/`). Repeated snapshots mean it can't
  catch up, not that it's merely slow.
- **DO** move leadership off a member before defragging it.
- **DO** find heavy writers with an etcd watch that counts key prefixes only (never print
  values):
  `timeout 60 etcdctl watch --prefix / -w fields | grep '^"Key" : ' | awk -F/ '{print $2"/"$3"/"$4"/"$6}' | sort | uniq -c | sort -rn`
- **DON'T** assume `kubectl get --raw /metrics` apiserver counters show cluster-wide writes:
  they cover one apiserver and missed the Longhorn storm entirely.
- **DON'T** rely on `vmsingle` during a gr0 outage: its volume had a replica on gr0 and
  faulted.

## Follow-ups
- [ ] Find what tipped the loop over at ~01:22 on 12-03 (etcd-gr0 and rke2 logs around
      01:15-01:27, Longhorn manager logs, link throughput).
- [ ] Periodic etcd defrag (rke2 doesn't defrag automatically), or an alert on etcd
      free-page ratio (`etcd_mvcc_db_total_size_in_bytes` vs `..._in_use_in_bytes`).
- [ ] More catch-up headroom: raise etcd snapshot catch-up entries (default 5000) via
      rke2 `etcd-arg` so a slow follower can catch up from the log instead of needing a
      full snapshot.
- [ ] Measure fra0/fra1 -> gr0 bandwidth on the WireGuard path; 2.7 MB/s is low for a
      control-plane peer.
- [ ] Longhorn ping-pong: investigate why a still-running `longhorn-manager` on a node
      whose kubelet is dead fights the takeover (upstream behaviour/settings), and
      whether it can be fenced off automatically.
- [ ] Alert: etcd member raft-index lag, repeated `receiving database snapshot`,
      rke2-server restart count.
- [ ] Check the 4 Longhorn volumes left `detached`/`unknown` after recovery
      (`pvc-28cec55e`, `pvc-53ee1ad1`, `pvc-c0619c46`, `pvc-eaa2b127`). They may simply
      be unused.
- [ ] Check whether `vmsingle` lost data for 01:22-18:03.
