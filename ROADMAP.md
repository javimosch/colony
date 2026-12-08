# Roadmap

Every milestone ships with tests, README/guide updates and **its own release**.
colony follows the [agent-first CLI specs](https://cli-specs.intrane.fr): from
M4 on, `cli-spec-conformance` runs in the test suite and a milestone that
breaks a MUST does not ship.

| | release | milestone | scope | status |
|---|---|---|---|---|
| M0 | v0.1.0 | single node | spec dir, reconcile loop, cell pods, restart backoff | done |
| M1 | v0.1.0 | cluster | HTTP control plane, node join + heartbeat, least-loaded scheduler, reschedule on node loss | done |
| M2 | v0.1.0 | lifecycle | exec liveness probes, spec generations, rolling replace, `rollout` | done |
| M3 | v0.1.0 | services | round-robin TCP proxy across nodes, `$PORT`, `binds` | done |
| M4 | v0.2.0 | images + output/guide specs | app images (tarball → content-addressed dir, mounted read-only at /app); `help-json`, typed errors, exit codes 80-119, `guide` | done |
| M5 | v0.3.0 | daemon spec | `serve`, `GET /_health`, `daemon start/stop/status` for the server (node agent: M14) | done |
| M6 | v0.4.0 | config | `env` map, server-side secrets injected as env, never echoed by `get` | done |
| M7 | v0.5.0 | jobs | run-to-completion pods (`kind: job`, completions, exit status) and `every_s` schedules | done |
| M8 | v0.6.0 | resources | memory requests, node capacity, fit-aware scheduling, `Pending` reasons | done |
| M9 | v0.7.0 | placement | node labels, `node_selector`, spread replicas across nodes | done |
| M10 | v0.8.0 | maintenance | `cordon`, `uncordon`, `drain` | done |
| M11 | v0.9.0 | readiness | readiness probes; only Ready instances receive service traffic | done |
| M12 | v0.10.0 | discovery | every pod gets `COLONY_SVC_<NAME>=host:port` for each service | done |
| M13 | v0.11.0 | events | append-only event log (`colony events`): placements, restarts, probe failures | done |
| M14 | v0.12.0 | remote logs | `colony logs` from anywhere, fetched through the server from the node | done |
| M15 | v0.13.0 | metrics | `GET /metrics` in Prometheus text format | done |
| M16 | v0.14.0 | transport security | TLS on the server, per-node join tokens | done |
| M17 | v0.15.0 | state | `export` / `import`, durable writes (fsync), restore drill test | done |
| M18 | v0.16.0 | feedback + update specs | `feedback`, `update` (verified self-update from GitHub releases) | done |
| M19 | v0.17.0 | OCI VM pods (spike) | `runtime: spore` + `image: nginx:1.25`: run an OCI image as a spore KVM guest (see sub-roadmap below) | spike done: jobs/workers go, services no-go (docs/spore-spike.md) |
| M20 | v1.0.0 | 1.0 | conformance gate in CI-style test, k3s re-benchmark on a throwaway VM, docs freeze | done |
| M21 | v1.2.0 | volumes | node-pinned named volumes for cell pods: bind to the first node, wait for it when down, `volumes` / `volume release`; motivated by the machin-esetres example | done |

## Sub-roadmap: Docker-style pods and chart conversion (spore)

Why: a cell jail runs on the host's `/usr`, so an OCI image (own libc, own
filesystem) cannot run as is. A spore pod boots its own kernel, so the
image's flattened filesystem can be the guest's root disk, which gives real
Docker semantics. Goal: parse small and medium k3s manifests and Helm charts
(a web app, a worker, a database with one volume) into colony pods, and report
everything dropped. M19 is the spike; S1–S6 grow it.

| # | Scope | Notes |
|---|-------|-------|
| S0 | spike: check spore's current code and its limits (vCPU, disk, NIC, reach list) | **done** (v0.17.0): [docs/spore-spike.md](docs/spore-spike.md), go for jobs/workers, no-go for services |
| S1 | OCI pull: manifest and layers from a registry, flattened into a raw/ext4 disk cached by digest | like M4 images, no Docker daemon |
| S2 | guest init: env and secrets, entrypoint/cmd, exit code reported back (jobs) | tiny static init in the guest |
| S3 | guest kernel: one shared minimal bzImage, shipped or downloaded and verified | |
| S4 | networking: virtio NIC ↔ `expose`, node port forwarded into the guest | **workaround in v1.1.0**: reverse relay (guest dials out, `colony vmrelay` pairs clients); native inbound in spore still wanted |
| S5 | volumes: a second disk per pod (needs spore multi-disk) | enables a one-volume database |
| S6 | `colony convert`: k8s YAML / `helm template` output → colony pods (`runtime: spore`), with a JSON report of dropped fields | Deployment, StatefulSet (1 volume), Job, CronJob→`every_s`, Service, ConfigMap/Secret, sidecars as extra processes in the VM |

Expected costs: VM pods start in the Firecracker class (~100 ms+, not 4 ms),
each VM costs memory, and volumes need spore work. Will not convert: CRDs and
operators, RBAC, Ingress controllers, and anything that calls the Kubernetes
API from inside a pod.

After 1.0: WireGuard mesh / pod-to-pod network (needs root on every node),
HA control plane.

Out of scope: Kubernetes API compatibility, CRDs, multi-tenant RBAC. Helm only
through one-way `colony convert` of rendered templates (S6).
