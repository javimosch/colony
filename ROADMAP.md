# Roadmap

Each milestone ships with tests and README updates. `v0.1.0` (the first
stable release) is cut after M3.

| | milestone | scope | status |
|---|---|---|---|
| M0 | single node | spec dir, reconcile loop, cell pods, restart backoff | done |
| M1 | cluster | HTTP control plane (token auth), node join + heartbeat, scheduler (least-loaded), reschedule on node loss, remote CLI | done |
| M2 | lifecycle | exec liveness probes, spec hashing → rolling replace on change, `colony rollout` status | done |
| M3 | services | named services: node-local TCP proxy round-robins to a pod's instances across nodes; **v0.1.0** | done |
| M4 | images | rootfs directories/tarballs per pod, mounted read-only by cell | |
| M5 | VM pods | `runtime: spore` runs the instance as a KVM guest | |
| M6 | network | WireGuard mesh between nodes, pod-to-pod addressing | |

Out of scope: Kubernetes API compatibility, Helm, CRDs, multi-tenant RBAC.
