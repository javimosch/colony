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
| M17 | v0.15.0 | state | `export` / `import`, durable writes (fsync), restore drill test | |
| M18 | v0.16.0 | feedback + update specs | `feedback`, `update` (verified self-update from GitHub releases) | |
| M19 | v0.17.0 | VM pods | `runtime: spore` runs an instance as a KVM guest | |
| M20 | v1.0.0 | 1.0 | conformance gate in CI-style test, k3s re-benchmark on a throwaway VM, docs freeze | |

After 1.0: WireGuard mesh / pod-to-pod network (needs root on every node),
HA control plane.

Out of scope: Kubernetes API compatibility, Helm, CRDs, multi-tenant RBAC.
