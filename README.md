# colony

A lightweight, k8s-shaped orchestrator in [machin](https://github.com/javimosch/machin)
whose pods are [cell](https://github.com/javimosch/cell) jails (≈4 ms each)
instead of containerd containers. A colony of cells. [spore](https://github.com/javimosch/spore)
VM pods come later as a second runtime class.

**Status: M0 spike, single node.** Not Kubernetes-compatible, no security claim.

```sh
./build.sh                         # -> build/colony (~50 KB)
colony apply -f examples/web.json  # declare desired state
colony agent                       # reconcile loop (200 ms)
colony get                         # instances as JSON
colony logs web-0
colony delete web
```

Pod spec: `name`, `cmd[]`, `replicas`, `restart` (`always`|`never`),
`net` (`none`|`host`), `mem` (cgroup cap). State lives in `$COLONY_HOME`
(default `~/.colony`): `pods/` = desired, `run/` = actual. Crash-looping pods
back off exponentially (100 ms → 10 s).

## First numbers (2026-12-07)
Throwaway Debian 12 KVM VM on pve2: 2 vCPU, 2 GB RAM, 6 GB disk. Each pod is a
`sleep`; for k3s the busybox image was pulled beforehand and pods requested 1m CPU / 1Mi memory.

| | colony M0 | k3s (v1.x, default install) |
|---|---|---|
| 50 pods → Running | **0.15 s** | 27.3 s |
| 100 pods → Running | **0.44 s** | failed: the API server stopped answering (TLS handshake timeout); host had 39 MB free |
| node ready | instant (no server) | 12.0 s |
| control-plane idle RSS | **0.9 MB** (agent) | 784 MB k3s-server + 125 MB containerd |
| binaries | 50 KB colony + 155 KB cell | 82 MB k3s |

This is not like-for-like: colony M0 has no API server, scheduler, images, overlay network,
or probes, which is exactly where k3s spends its time and memory. Read it as the floor
colony starts from, not a finished comparison. Single run, no repetition.

## M0 limits (honest)
- one node; no scheduler, no API server (the spec dir *is* the API)
- pods run host binaries (cell binds /usr read-only); no OCI images yet
- networking: loopback-only or host net; no pod overlay, no Services
- no readiness/liveness probes

## Next
M1: HTTP control plane + multi-node join + scheduler · M2: OCI rootfs unpack ·
M3: veth/WireGuard pod network · M4: spore runtime class · bench vs k3s on rbm4.
