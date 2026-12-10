# colony and k3s: how compatible is it?

An estimate, not a measurement. It was written for v1.3.0 (2026-12-08) and
updated for v1.4.0 and v1.5.0 the same day, as the gaps below were closed. The percentages are a judgement of how much of each
Kubernetes feature small and medium setups use that colony covers.

## Direct compatibility

**At v1.3.0: 0%.** colony could not read Kubernetes YAML or Helm charts,
kubectl could not talk to it, and it had no Kubernetes API.

**Now (v1.12.0): partial.** `colony apply -f` takes Kubernetes YAML and
`helm template` output, `colony convert` shows the mapping and what is dropped,
and a subset of the Kubernetes API serves kubectl and `helm` (install, upgrade,
rollback, uninstall). With a VM kernel on the server, image containers run
inside their own image, and the Bitnami redis, postgresql and wordpress charts
run. There are no CRDs or operators.

## Feature coverage: about 35% at v1.3.0, 50% at v1.4.0, 55% at v1.5.0, about 57% at v1.6.0, about 59% at v1.7.0, about 65% at v1.8.0, about 89% now

| Kubernetes feature | colony at v1.5.0 (v1.3.0 value in brackets where it changed) | Coverage |
|---|---|---|
| Deployment (replicas, rolling update) | replicas, one-at-a-time rolling updates, rollout status; no surge/unavailable settings | ~70% |
| Job | `kind: job`, `backoff_limit` | ~70% |
| Liveness / readiness / startup probes | command probes, startup probes gate the others; `convert` turns HTTP/TCP probes into commands | ~80% (60%) |
| Env and Secrets | env, secrets, configs, both as files (`files`), roll on change; envFrom via `convert` | ~75% (50%) |
| Container images | OCI images as spore VMs (`oci`), public or private registries (Bearer or Basic login), up to four volumes, secrets and files; one process per pod | ~70% (25%) |
| Scheduling | labels (`node_selector`), memory and cpu fit, spreading, `max_per_node`, cordon/drain, taints and tolerations (NoSchedule, NoExecute eviction), pod affinity and anti-affinity by pod name with a topology label, preferred labels, priority ordering; topologySpreadConstraints for a pod's own replicas (maxSkew over a node label or the node, DoNotSchedule or ScheduleAnyway; the first constraint only); no preemption, no weights | ~75% (45%) |
| CronJob | cron `schedule` (5 fields and macros), `tz`, `concurrency` Forbid/Replace, catch-up of missed runs, `colony cron` to check a schedule, `convert` keeps all three; no Allow (one run at a time), no suspend, no job history limits | ~80% (40%) |
| CPU / memory limits | memory and cpu requests scheduled against node capacity and enforced: by cgroups where delegated, otherwise by the agent (cpu: pause past budget; memory: kill past mem, reason OOMKilled); one value is both request and limit; spore VMs get mem as guest RAM | ~75% (40%) |
| Ops | events, remote logs, Prometheus `/metrics`, TLS + node join tokens, export/import, namespaces with quotas (pods, memory, CPU) and `NAME.NS.svc.cluster.local` names, namespace-scoped tokens (view/edit); pod names are cluster-wide, fixed roles (Role, RoleBinding, ClusterRole and ClusterRoleBinding are accepted by the Kubernetes API and stored, as charts ship them, but not enforced), a primary with standbys (state copied every 500 ms, epoch fencing; promotion by timeout or by hand, or, with `--peers`, by majority election with leases: no split brain, but replication is still asynchronous, so the last ~500 ms of writes may be lost; with `--sync-writes` volume placement is majority-acknowledged, other writes are not yet, unlike k3s with embedded etcd) | ~70% (40%) |
| Networking (Services, DNS, Ingress) | TCP port on every node (like NodePort); cluster IPs (127.77/16) and pod IPs (127.78/16) served by each node's proxy, names resolve to them, a service port shared across services, `*_SERVICE_HOST/PORT`; HTTP Ingress by host and path (`convert` maps Ingress); live `/colony/services.env`. HTTPS at the ingress (one certificate per node, real client address and proto passed on). Loopback-only (host-network pods), no SNI or ACME, no network policies | ~70% (20%) |
| StatefulSet | `kind: stateful`: stable names (name-0 ...), ordered start (each waits for the previous to be Running and ready), a volume per replica (data-name-0, pinned to its node), each replica's address in `/colony/services.env`; no per-replica DNS name, no partitioned rollouts, no PersistentVolumes | ~70% (30%) |
| Volumes | host binds, node-pinned named volumes (directories, or ext4 disks for `oci` pods, up to four per VM), sub-directory mounts (subPath), scratch dirs (emptyDir), list with sizes and users, delete, move between live nodes with a checksum, size limits (`volume_sizes`, checked every second, from PVC storage), point-in-time snapshots, copies to other nodes, and restore onto another node after a node loss; config/secret files; no storage drivers or continuous replication | ~70% (25%) |
| kubectl, YAML/Helm, CRDs, operators | `colony apply -f` / `delete -f` take Kubernetes YAML (and `helm template` on stdin) directly, `colony convert` shows the mapping; a Kubernetes API subset for kubectl: `get` pods/nodes/namespaces (server-side tables), `create`/`apply` (client and server-side)/`replace`/`delete` for Deployments, StatefulSets, DaemonSets, Jobs, CronJobs, ConfigMaps, Secrets; `colony kubeconfig`; scoped tokens honoured. `edit`/`label`/`scale`/`patch` (strategic merge, merge, JSON patch, `/scale`); `logs -f`, `get -w` (polled watch), events (`get events`, describe), live workload status (`rollout status`, READY columns). `exec` (with `-it`), `cp`, `port-forward`; `helm install/upgrade/rollback/uninstall`, including image-entrypoint charts (stock `helm create`, Bitnami redis, postgresql, wordpress + mariadb) when the server has `COLONY_VM_KERNEL` (containers become spore VMs of their image; exec probes run inside the VM). No CRDs or operators | ~70% (0%) |
| DaemonSet | `kind: daemon`: one instance per Ready node matching `node_selector`, named name-<node>, node-local volumes; a joining node gets one, a cordoned node loses it; tolerations honoured; no update strategy (a changed spec restarts every node's instance at once; no maxUnavailable, no OnDelete) | ~70% (10%) |

The estimate before the work was 55–60%. v1.4.0 came out at about 50%,
because an `oci` pod could not have volumes, secrets or files. In v1.5.0
they can: one volume (an ext4 disk), secrets and files. A real
`redis:7-alpine` kept its data across a restart. That puts v1.5.0 at
about 55%. In v1.6.0, private registries and up to four volumes per image
pod raised the images and volumes rows. The overall estimate is about 57%:
two rows are a small part of the whole. In v1.7.0, startup probes and cpu
requests (scheduled, and capped where the host allows) raised the probes and
limits rows: about 59%. In v1.8.0, `kind: stateful` and `kind: daemon`
took the StatefulSet and DaemonSet rows to about 70% each: about 65%. After
v1.8.0, cluster IPs, pod IPs and an HTTP Ingress took networking to about
65%: about 67%. Real cron schedules took CronJob from 45% to about 80%:
about 69%. Taints, tolerations, affinity and priorities took scheduling
from 45% to about 75%: about 71%.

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

## Progress up to v1.5.0

| Gap | Status |
|---|---|
| 4. config and secrets as files | done: `files` + `colony config` (Env and Secrets ~50% → ~75%) |
| 3. networking | done: names (needs cell --hosts-file), live /colony, expose_mode http |
| 2. `colony convert` | done: workloads, Services, ConfigMaps, Secrets, with notes; YAML subset reader in MFL |
| 1. OCI images | done: `oci` on spore pods (pull with token auth, digest checks, layer flattening in a jail, cache), `colony pull`, `convert --kernel` |

## Remaining gaps at v1.12.0

Roughly by impact:
- **High availability (experimental):** three servers can elect a primary by
  majority, but only volume placement is majority-acknowledged (with
  `--sync-writes`). Pods, secrets, tokens and the rest are copied
  asynchronously, the group cannot be changed while running, and it has been
  tested only with all servers on one machine. k3s with embedded etcd covers
  all of this.
- **Networking:** cluster and pod IPs are node-local loopback, not a routed
  pod network; no network policies.
- **Kubernetes API:** a subset; no CRDs or operators.
- **Access control:** namespace-scoped tokens with fixed roles; RBAC objects
  are stored, not enforced.
- **Workload details:** per-replica DNS names, partitioned rollouts, DaemonSet
  update strategy.
- **Scale:** built for one to a few machines.

## WordPress bench

The Bitnami `wordpress` chart (+ MariaDB) installed with `helm`, both pods
ready after 59 to 100 s (3 runs) on a Linux container with 8 cores, 9 GB and
KVM. It is a check that a stock chart starts in reasonable time, **not** a
comparison with k3s: k3s was not measured.
