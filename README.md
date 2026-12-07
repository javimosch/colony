# colony

A lightweight, k8s-shaped orchestrator in [machin](https://github.com/javimosch/machin)
whose pods are [cell](https://github.com/javimosch/cell) jails (≈4 ms each)
instead of containerd containers. A colony of cells. [spore](https://github.com/javimosch/spore)
VM pods come later as a second runtime class.

**Status: pre-release (`0.1.0-dev`), M1 done: multi-node cluster.** Not
Kubernetes-compatible, no security claim. See [VISION](VISION.md),
[NORTH-STAR](NORTH-STAR.md), [ROADMAP](ROADMAP.md).

## Cluster mode (M1)

```sh
export COLONY_TOKEN=$(head -c 24 /dev/urandom | base64)   # same on every machine
colony server --host 0.0.0.0 --port 7470                  # control plane
COLONY_SERVER=http://ctl:7470 colony node --name n1       # on each node
export COLONY_SERVER=http://ctl:7470
colony apply -f examples/web.json && colony get && colony nodes
```

The server keeps desired state in plain files and runs one scheduler
goroutine. That goroutine is the only writer of placements: each instance goes
to the live node with the fewest instances. Nodes send a heartbeat every second
and get back exactly the instances they should run. A node silent for 10 s
(`COLONY_NODE_TIMEOUT_MS`) is NotReady, and its instances are placed elsewhere.
A node that cannot reach the server **keeps running what it has**, so a
partitioned node and its replacement can run the same instance at once until
the partition heals. There is no fencing yet. Exit codes: 0 ok, 1 error,
2 usage, 3 server unreachable.

## Lifecycle (M2)

- **Liveness probe**: `"probe": ["curl","-sf","localhost:8080/health"]` is run
  on the node, outside the jail, every `probe_every_ms` (default 2000) with a
  2 s timeout. After `probe_fails` failures in a row (default 3), the instance
  is killed and restarted under the normal backoff.
- **Rolling replace**: every instance records the spec generation it started
  from (a CRC-32 of cmd/net/mem/restart/probe). When the spec changes, each node
  replaces one out-of-date instance of a pod at a time, and only while all its
  other instances of that pod are Running. `colony rollout NAME` reports
  `{desired, running, updated, complete}`. A replaced instance gets SIGTERM and
  a grace period, so with `net: host` its successor may fail to bind the port
  for a moment; the crash backoff retries it. Changing only `replicas` scales
  without restarting anything.

## Local mode (M0)

```sh
./build.sh                         # -> build/colony (~120 KB)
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

## Tests

`tests/local.sh`, `tests/lifecycle.sh` (probe restart, rolling update never below 2/3 Running) and `tests/cluster.sh` (server and 2 nodes on localhost:
spread, auth, node loss → reschedule, scale, delete). Each takes under 10 s.

## Limits (honest)
- server is a single point of control: no HA, no TLS. Put it behind a TLS proxy or a private network
- no fencing of partitioned nodes (see above)
- pods run host binaries (cell binds /usr read-only); no OCI images yet
- networking: loopback-only or host net; no pod overlay, no Services
- probes are exec on the node only (no in-jail exec, no readiness gating)
- rolling replace is per node: across nodes, updates run in parallel

## Next
See [ROADMAP](ROADMAP.md).
