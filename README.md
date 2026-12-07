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

## M0 limits (honest)
- one node; no scheduler, no API server (the spec dir *is* the API)
- pods run host binaries (cell binds /usr read-only); no OCI images yet
- networking: loopback-only or host net; no pod overlay, no Services
- no readiness/liveness probes

## Next
M1: HTTP control plane + multi-node join + scheduler · M2: OCI rootfs unpack ·
M3: veth/WireGuard pod network · M4: spore runtime class · bench vs k3s on rbm4.
