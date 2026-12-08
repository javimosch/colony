# colony and k3s: how compatible is it?

An estimate, not a measurement. It was written for v1.3.0 (2026-12-08) and is
updated as gaps close. The percentages are a judgement of how much of each
Kubernetes feature small and medium setups use that colony covers.

## Direct compatibility: 0% at v1.3.0

colony cannot read Kubernetes YAML or Helm charts, kubectl cannot talk to it,
and it has no Kubernetes API. A k3s setup has to be rewritten as colony JSON
pod specs. `colony convert` (sub-roadmap S6, see below) addresses this.

## Feature coverage: about 35% at v1.3.0

| Kubernetes feature | colony at v1.3.0 | Coverage |
|---|---|---|
| Deployment (replicas, rolling update) | replicas, one-at-a-time rolling updates, rollout status; no surge/unavailable settings | ~70% |
| Job | `kind: job`, `backoff_limit` | ~70% |
| Liveness / readiness probes | command probes only; no HTTP/TCP probes, no startup probe | ~60% |
| Env and Secrets | env vars and secrets (mode 0600, roll pods when changed); no ConfigMaps, no secrets as files | ~50% |
| Scheduling | labels (`node_selector`), memory fit, spreading, `max_per_node`, cordon/drain; no affinity, taints or priorities | ~45% |
| CronJob | fixed interval (`every_s`) only; no cron syntax or overlap policy | ~40% |
| CPU / memory limits | memory only | ~40% |
| Ops | events, remote logs, Prometheus `/metrics`, TLS + node join tokens, export/import; one control-plane server, no HA, no RBAC, no namespaces | ~40% |
| StatefulSet | volumes pinned to a node; no stable per-replica names, ordered starts, or a volume per replica | ~30% |
| Container images | `.tar.gz` filesystems (or spore VMs); no OCI/Docker images, one process per pod, no sidecars or init containers | ~25% |
| Volumes | host binds + node-pinned named volumes; no PersistentVolumes or storage drivers, no replication | ~25% |
| Networking (Services, DNS, Ingress) | TCP port on every node, round-robin (like NodePort); no cluster IPs, no DNS (env vars only), no pod network, no network policies, no Ingress or HTTP layer, client IP lost | ~20% |
| DaemonSet | approximated with replicas + `max_per_node` | ~10% |
| kubectl, YAML/Helm, CRDs, operators | none | 0% |

## What the examples show

Eight self-hosted apps run on colony and pass their tests (`tests/ex-*.sh`):
machin-esetres, bkn, grange, vigie, poche, portier + machin-idp and
machin-vault. All are single-binary apps with one data volume and TCP
services, which is where colony is strongest. Anything that assumes Kubernetes
networking, OCI images or sidecars does not run unchanged.

## The four gaps that move the numbers most

1. **OCI images**: run off-the-shelf software (Postgres, Redis) unchanged.
2. **`colony convert`**: Kubernetes YAML / `helm template` output to colony
   pods, with a report of what was dropped.
3. **Networking**: service names, addresses that update without a restart,
   and an HTTP mode that passes the client IP.
4. **Config and secrets as files**: many charts mount config files.

Closing them would put feature coverage at roughly 55–60%. Full parity is not
a goal: colony is not Kubernetes.

## Progress

| Gap | Status |
|---|---|
| 4. config and secrets as files | done: `files` + `colony config` (Env and Secrets ~50% → ~75%) |
| 3. networking | done: names (needs cell --hosts-file), live /colony, expose_mode http |
| 2. `colony convert` | done: workloads, Services, ConfigMaps, Secrets, with notes; YAML subset reader in MFL |
| 1. OCI images | planned |
