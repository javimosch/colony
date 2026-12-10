# Changelog

## v1.12.2 (2026-12-10) — OOMKilled is reported

- Fixed: a pod killed for memory by the kernel's cgroup cap restarted with no
  reason; `OOMKilled` was recorded only when colony's own 100 ms check killed
  it first. Needs **cell 1.2.0**; with an older cell nothing changes.
- Known flaky test, also on v1.12.1: the `tty stdin` check in `tests/kubeexec.sh`.

## v1.12.1 (2026-12-10) — one cluster IP per service

- Fixed: when two nodes' heartbeats arrived together, one service could be
  given two different cluster IPs, so nodes disagreed on its address
  (`tests/clusterip.sh` failed about half the time; 40 of 40 passes after the
  fix). The bug is in v1.12.0 and v1.11.0 too.

## v1.12.0 (2026-12-10) — majority election and `--sync-writes` (experimental)

**Behaviour changes if you use `--follow`:** a server that holds state and was
never a standby now refuses to follow (add `--discard-state`).

### Majority election and `--sync-writes`: experimental

New in this release and **experimental**: it has been tested on one machine
with local servers and injected faults (kill -9, SIGSTOP), not on a real
network; those tests found several real bugs while it was being built (see
below). Do not rely on it for data you cannot afford to lose.

What it guarantees, while a majority of the servers is up and reachable by each
other:

- **One primary per term.** A server that cannot reach a majority never
  promotes (it first asks whether it would win, so it does not disturb a
  working primary). Votes are persisted before they are answered and a voter never
  grants one term twice.
- **A stale primary does not serve.** The lease is checked on every request, so
  a primary that was frozen past its lease refuses its first request when it
  resumes, and steps down when it hears the newer term.
- **With `--sync-writes`, volume placement is durable.** A write to a volume
  binding, a move, a delete or a snapshot order that was acknowledged (HTTP 200)
  is on a majority's disks and is on the new primary after a failover. Two
  concurrent decisions about one volume cannot both win (compare-and-set under
  the log lock, in one term). A new primary serves nothing until its first entry
  commits.
- **503 on a guarded write means "unknown"**, not "failed": the entry may still
  be finished by the next leader. Retry; the operations are idempotent.
- **Joining never destroys a server's own state.** A group is created by one
  server started once with `--bootstrap`; its state becomes the group's. Any
  other server that holds state and is not a member refuses to start (or, if its
  leader is of another group, refuses to follow it) and keeps its files.
  `--discard-state` joins anyway and *moves* the old state to
  `<state>/aside/`. A server that holds no copy of the group's state cannot
  vote or campaign. Before a mirror overwrites what a server wrote as primary,
  or deletes half or more of what it holds (a primary that lost its disk), a copy
  is saved to `<state>/aside/` (the last five are kept; they contain secrets).
- **Turning `--sync-writes` on later** puts the leader's existing volume
  bindings in the log, and every server ends up with exactly those. The leader is
  the server with the freshest copy. Use the same setting on every server:
  servers that differ do not vote for each other.

Changed for `--follow` (released behaviour): a server with state of its own that
has never been a standby now refuses to follow. This includes an old primary
being turned into a standby after a failover: add `--discard-state`.

What it does NOT guarantee:

- **Everything else is still copied asynchronously**: pods, configs, secrets,
  tokens, quotas, namespaces, Kubernetes objects. A failover can lose the last
  ~500 ms of acknowledged writes to them. This is not etcd-level HA.
- **The group is static**: `--peers` is fixed at start, there is no membership
  change, and 2 servers tolerate no failure (the server warns about an even
  count).
- **It assumes the clocks run forward.** Leases and election timeouts use the
  local clock; a clock that jumps can lengthen or shorten a lease.
- **Running containers are not protected by it**: nodes keep running their
  instances through a failover and report them to the new primary.
- **Timing under load.** The tests use short timeouts (a 1.2 s lease). With the
  defaults (2 s lease, 3-5 s election) they are less sensitive, but a machine so
  loaded that a heartbeat takes more than a second can cause needless elections.

Cost: a new group takes 3 to 5 s to serve its first request (about 1.4 s in an
earlier build of this work).

Found by the tests while building it (each is fixed, each has a test):
a standby's state pull had no timeout, so a frozen leader stopped the standby's
election (`http_request` has none; every peer and node call is now bounded); a
voter could grant one term twice when two candidates asked at once (the vote is
now one critical section); an acknowledgement could be counted for an entry
nobody stored (acks now count only if the follower reports it holds the entry);
election delays that collided round after round (now drawn at random once per
silence); and a write waited for the slowest follower (it now commits on the
first majority, so a frozen follower costs nothing).

Also found and fixed before release: a server joining a group deleted its own
state; a new primary could seed the log several times and erase acknowledged
writes; a lagging follower could be sent a half-applied snapshot; an
interrupted snapshot install kept partial state; several decisions were taken
before the lock that protects them (also compare-and-set on a single server);
and elections that could not be won made a healthy primary step down (now a
pre-vote).

### Known limitations (not new in this release)

- helm is tested with 3.16.3. A newer helm failed on the CI runner at install
  (`the body must be a Secret object as JSON`).
- `kubectl cp` into a pod needs `--no-preserve=true` when your user ID is not
  1000.
- Test failures also seen on v1.11.0, not investigated: `tests/clusterip.sh`
  often fails (the cluster IP check), `tests/kubelogs.sh` fails now and then on
  timing, and `tests/initc-vm.sh` fails its restart check in the test container.
  CI can be red because of the first two.

### WordPress bench

The stock Bitnami `wordpress` chart (WordPress + MariaDB, each in a spore VM),
installed with `helm` on a Linux container with 8 cores, 9 GB and KVM; time for
both pods to be ready, 3 runs per build, alternated:

| build | run 1 | run 2 | run 3 |
|---|---|---|---|
| v1.12.0 | 100 s | 75 s | 59 s |
| the same without the join, election and locking fixes | 66 s | 82 s | 68 s |

The ranges overlap: no slowdown was found. This measures colony's own chart
start-up, not colony against k3s. On a heavily loaded machine with a nearly
full disk the same chart did not become ready within 400 s: MariaDB failed its
liveness probe and restarted.


- HA by majority election (`colony serve --peers ... --advertise ...`, step 1
  of docs/ha-quorum.md): terms and persisted votes, a primary lease checked on
  every request (a frozen primary refuses its first request after resuming),
  voters that refuse while they hear a live leader, candidates compared by
  (term, snapshot stamp), `--lease-ms` and `--election-ms`, warnings in
  `colony ha`. A server that cannot reach the others never promotes. State is
  still copied asynchronously (the last ~500 ms may be lost) and writes are not
  majority-acknowledged (step 2, open): this is not etcd-level HA.
- `--sync-writes` (step 2a of docs/ha-quorum-step2.md): volume bindings and
  the move/delete/snapshot markers go through a replicated log of file
  operations, acknowledged by a majority before they take effect; a new leader
  commits a no-op before serving (Raft 5.4.2); votes compare the last log
  entry; followers are caught up on heartbeats; a 503 means "unknown". A server
  refuses to start with the flag if a peer lacks `/v1/append`. Everything else
  is still copied asynchronously (step 2b).
- Bounded peer and node calls (`http_request` has no timeout: `colony ha`
  hung against a frozen server), a stable election timer, and tests that no
  longer leak their `cell run` jails (`tests/reap`).

## v1.11.0 (2026-12-09) — helm, image VMs, RBAC objects, topology spread

- helm works against colony: install, upgrade, rollback, history, status,
  list, uninstall. New: Services and ServiceAccounts in the Kubernetes API,
  dotted names for stored-only objects, set-based label selectors on
  stored objects, `/openapi/v2` (protobuf) for helm's validation.
- Containers run inside their image: with `COLONY_VM_KERNEL` set on the
  server, the Kubernetes API runs every image container as a spore VM
  (the image's entrypoint when there is no command). The stock `helm create`
  chart and the Bitnami redis chart work. Without it, a container with no
  command is refused with a per-container error.
- PodDisruptionBudget (policy/v1) and NetworkPolicy (networking.k8s.io/v1),
  stored only.
- PersistentVolumeClaim and Ingress in the API. The Bitnami postgresql and
  wordpress (+ mariadb) charts run (tests/helm-vm.sh, ~5 min).
- Image VMs: same-image initContainers; emptyDirs shared across subPaths
  and containers (tmpfs, empty as in Kubernetes); runAsUser, runAsGroup and
  fsGroup; projected volumes; single-file subPath mounts; volume subPaths;
  claim template sizes; /dev/shm; /dev/stdout links; app output through a
  pipe a non-root app can reopen; Service names reachable from a VM; the
  command in the initrd instead of the kernel command line (postgres's env
  was too long); guest RAM sized from the unpacked image.
- Image VMs: initContainers with another image run too, chrooted in that
  image's root (pulled and unpacked into the guest), with their emptyDirs
  and the app's volumes; no longer dropped. emptyDirs live on a sparse
  scratch disk made anew at each start, not in guest RAM
  (`medium: Memory` stays tmpfs). Volumes were already disk images on the
  node. tests/initc-vm.sh (~25 s, needs KVM and Docker Hub).
- Image VMs: exec probes run inside the guest, with the app's env,
  workdir and user (a second relay: the guest's execd answers rc=N within
  1.5 s); they used to become port checks, which a hung app passed.
- Image VMs: the image root is an ext4 disk built once at pull time
  (root.img); each VM boots its own sparse copy, fresh at every start, so
  the unpacked image no longer takes guest RAM (one disk slot; images
  pulled earlier are re-flattened once; with no slot left the RAM root is
  used). The root copy and the emptyDir disk mount without write barriers
  (each flush was an fdatasync on the node: a busy app's stop took minutes).
- Liveness probes honour initialDelaySeconds (Bitnami postgres was killed
  mid-initialisation once its exec probe really ran).
- Kubernetes API: Role, RoleBinding, ClusterRole and ClusterRoleBinding
  (rbac.authorization.k8s.io/v1, cluster-wide ones included; names may have
  dots and colons), stored and served. **They are NOT enforced: colony
  still authorises by its fixed token roles (view/edit), whatever a Role or
  binding says. Do not rely on them to protect anything.** A
  namespace-scoped token gets 403 on the cluster-wide ones. Charts that
  ship RBAC install.
- Scheduling: topologySpreadConstraints for a pod's own replicas
  (maxSkew over a node label or the node; hard or soft; domains are the
  nodes the pod's selector allows, tainted ones included as in Kubernetes).
  DaemonSet tolerations were already honoured (docs corrected); an update
  strategy (maxUnavailable, OnDelete) is still missing.
- Fix: a stopped pod's VM disk copies (root.img, empty.img), exec relay
  port and start time are removed with the rest of its instance files.
- Fix: the VM relay paired clients with guest connections opened long
  before, which the app (mariadb) had already dropped. The guest now dials
  its app only when a client arrives, and a probe of a VM port succeeds
  only while the app listens (it used to pass on the relay alone).
- ConfigMap/Secret volume `defaultMode` and item `mode` execute bits.
- YAML double-quoted `\uXXXX` escapes (helm's JSON writes `&` as `\u0026`).
- Fix: a workload write converted helm's release Secrets too (215 kB of
  base64 for redis): over 1 GB and a hung request.

## v1.10.0 (2026-12-08) — kubectl works against colony

Nodes need [cell v1.1.0](https://github.com/javimosch/cell/releases/tag/v1.1.0)
or later (`cell exec`, private devpts).

- `kubectl exec -it`: a pty in the pod, with resize; `kubectl cp`. Needs
  cell with a private devpts in the jail.
- `kubectl port-forward` (SPDY/3.1 tunneled in a WebSocket), to any pod
  port in any net mode, through a relay run by `cell exec`.
- `kubectl exec` (WebSocket: stdin, stdout, stderr, exit code), through
  `cell exec` on the node; a dropped session kills the command in the pod.
- `kubectl rollout history` and `rollout undo`: Deployment revisions as
  ReplicaSets.
- Fix: `cordon` moved a node's running instances away, like a drain. A
  cordoned node now keeps what it runs and only gets nothing new. The
  scheduler's move also raced `drain`, which could then report fewer
  evictions than it caused.
- Kubernetes Events (`kubectl get events`, describe's events) and live
  status on Deployments, StatefulSets and DaemonSets (`rollout status`,
  READY / UP-TO-DATE). Nodes now report which instances run the current
  spec.
- `serve --tls-cert` now terminates TLS itself and pipes to the API on a
  loopback port, so streams work over https: `logs -f` and watches
  returned an error there before.
- `kubectl logs` (`-f`, `--tail`, `deploy/NAME` via `labelSelector`) and
  `kubectl get -w` (watch: ADDED, MODIFIED and DELETED events, also as
  tables).
- kubectl `edit`, `label`, `scale` and `patch`: strategic merge, JSON
  merge and JSON patch on stored objects, and the `/scale` subresource.
  A minimal OpenAPI v3 lets kubectl validate on the server. The whole
  workflow is checked with kubectl v1.37.3 (tests/kubectl.sh).
- kubectl writes: `create`, `apply` (client-side and `--server-side`),
  `replace` and `delete` for Deployments, StatefulSets, DaemonSets, Jobs,
  CronJobs, ConfigMaps and Secrets. `apply -f` and `convert -f` also take
  Kubernetes JSON.
- A read-only Kubernetes API (core v1 pods, nodes, namespaces) and
  `colony kubeconfig [--ca PEM]`, for `kubectl get` (server-side Tables,
  checked with kubectl v1.37.3 over https). Scoped tokens are honoured.
- Disaster recovery for volumes: `volume snapshot-copy --to NODE` and
  `volume restore --from S --node NODE` (rebinds, holds the pods until the
  restore is done; a returning old holder drops its stale copy).
- Fix: instances no longer inherit the node's listening sockets. A jail that
  outlived its node kept the node API port bound, so a restarted node could
  not listen.
- Ingress over HTTPS: `--ingress-tls-port --ingress-cert --ingress-key` on
  agent and node; the app sees `X-Forwarded-Proto: https` and the real
  client address.
- Volume snapshots: `colony volume snapshot|snapshots|restore|snapshot-delete`;
  point in time (users paused while packed), sha256-checked restore, queued
  to the holding node in a cluster.
- Volume size limits: `volume_sizes: ["data=1G"]` (convert maps PVC
  storage); past it the instance is killed and held with `VolumeFull`.
- A node whose `--api-port` cannot be bound exits (100) instead of
  advertising an API nobody answers; on the default port it warns and runs
  without the API.
- tests: every suite takes a free block of ports (`tests/freeport`), so
  parallel suites no longer collide.

## v1.9.0 (2026-12-08)

- Limits are enforced where cgroups are not delegated: the agent pauses a
  process tree past its `cpu` budget and kills one past its `mem` (reason
  `OOMKilled`). A 200m busy loop measured 20% of a core.
- `colony apply -f app.yaml` / `delete -f app.yaml` (and `-f -` for
  `helm template` output) take Kubernetes YAML directly: ConfigMaps, Secrets
  and workloads in one step, nothing written if a workload is invalid.
- Fix: convert no longer gives a namespace to workloads that have none.
- High availability: `colony serve --follow URL [--promote-after-ms N]`
  standbys copy the primary's state; `COLONY_SERVER` takes a list; automatic
  or manual promotion (`colony promote`), epoch fencing of a returning old
  primary, `colony ha`. A heartbeat that is refused (e.g. a revoked token) is
  reported as such.
- tests: cluster.sh waits for both nodes and uses a short node timeout.
- Access control: `colony access create NAME --namespace NS --role
  view|edit`, `access list|revoke|whoami`. Tokens are scoped to one
  namespace and stored only as a sha256; edit tokens cannot reach host binds,
  tolerations, priority, or secrets, configs and volumes outside `NS-...`.
- Namespaces: pod `namespace`, `colony get -n`, `colony namespaces`,
  `colony namespace delete`, services named `NAME.NS` and
  `NAME.NS.svc.cluster.local`; quotas (`colony quota set NS --pods --mem
  --cpu`) checked at apply and kept in export. convert keeps
  `metadata.namespace` and maps ResourceQuota to a quota command.
- Volumes: `colony volume move NAME --to NODE` (streamed over the node API,
  sha256-checked, pods stop and follow, the old copy is removed),
  `colony volume delete NAME` (refused while in use), sizes and users in
  `colony volumes`; sub-directory mounts (`NAME/sub:/target`, convert maps
  `subPath`) and `scratch` dirs (convert maps `emptyDir`).
- Removing a directory tree never follows a symlink.
- Cluster IPs: every exposed pod gets a stable address in 127.77/16, proxied
  on every node; names resolve to it; `port` sets the service port, so
  services can share one; `NAME_SERVICE_HOST/PORT`.
- Pod IPs: each running instance gets an address in 127.78/16 (`db-0`,
  `db-0.db`).
- Ingress: `--ingress-port` on agent/node; pods declare `ingress` host/path
  routes; `convert` maps Kubernetes Ingress.
- Service names now resolve to the cluster IP instead of the node address.
- Cron schedules for jobs: `schedule`, `tz`, `concurrency` (Forbid/Replace),
  catch-up of missed runs, `colony cron` to check one; `convert` keeps a
  CronJob's schedule, timeZone and concurrencyPolicy.
- A node port that another process already holds is skipped.
- Scheduling: node taints (`--taint`, NoSchedule and NoExecute eviction) and
  pod tolerations; affinity and anti-affinity by pod name with a topology
  label; preferred labels; priority ordering. `convert` maps tolerations,
  node affinity, self anti-affinity and PriorityClass. Node label keys may
  contain `/`. Pods are read in name order.

## v1.8.0 (2026-12-08) — StatefulSet and DaemonSet modes

- `kind: stateful` (StatefulSet): ordered start, a volume per replica,
  per-replica addresses in `/colony/services.env`.
- `kind: daemon` (DaemonSet): one instance per Ready node matching
  `node_selector`, node-local volumes.
- `convert` maps StatefulSets (volumeClaimTemplates per replica) and
  DaemonSets to these kinds.

## v1.7.0 (2026-12-08) — startup probes, cpu requests

- Startup probes: `startup` and `startup_timeout_ms`; liveness and readiness
  wait until it passes once. `convert` maps `startupProbe`.
- CPU: a pod's `cpu` is scheduled against node `cpu_capacity` (`colony node
  --cpu-capacity`) and passed to `cell --cpu` (cgroup `cpu.max`, enforced only
  where the cpu controller is delegated). `convert` keeps cpu limits/requests.

## v1.6.0 (2026-12-08) — private registries, up to four volumes per OCI pod

- Private registries: `colony registry set|delete|list`; logins used for
  Bearer token requests or Basic auth, kept in the secret store, shipped only
  to the nodes that need them.
- Up to four volumes per `oci` pod, each its own ext4 disk (needs spore with
  several `--disk`).
- Tests: two more fixed sleeps replaced by waits on state.

## v1.5.0 (2026-12-08) — storage for OCI pods: disk volume, secrets, files, clean stop

- Storage for `oci` pods: one volume as an ext4 disk (`volume_mib`), secrets
  as env and `files`, delivered in an appended initrd archive (never on the
  kernel command line); a clean stop (SIGTERM to the app, sync, unmount).
  Cached images are rebuilt when the guest init changes.

## v1.4.0 (2026-12-08) — k3s gaps: OCI images, convert, networking, config files

- OCI images (k3s gap 1): `oci` on spore pods, `colony pull`; layers
  flattened in a cell jail (needs cell `--tmp-mib`); `convert --kernel` turns
  workloads with an image into `oci` pods. An empty guest command now fails
  instead of reporting success.
- `colony convert` (k3s gap 2): Kubernetes YAML -> colony pods, configs and
  secrets, with a note for every loss; `--dir` writes files and apply.sh.
  Includes a YAML subset reader written in MFL.
- `files` cannot target system directories (/etc, /bin, /lib, ...).
- Networking (k3s gap 3): service names via cell `--hosts-file`, a live
  read-only `/colony` directory (services.env, hosts), and `expose_mode: http`
  (real client address in X-Forwarded-For, forged headers dropped).
- Config and secrets as files (k3s gap 4): `colony config set|delete|list`,
  pod field `files: ["/dir/name=config:X" | "=secret:X"]`, read-only mounts,
  rollout when a value changes, values shipped to the nodes that need them.
- `docs/k3s-compat.md`: what colony covers of k3s, and the plan for the four
  largest gaps.

## v1.3.0 (2026-12-08)

- Example: machin-vault as a scheduled job backing up grange's volume
  (`examples/vault-backup.json`, `tests/ex-vault.sh`): shared read-only
  volume, encrypted store, dedup, restore verified. `tests/volumes.sh` now
  checks that a second pod sharing a volume lands on the same node.

- Example: portier + machin-idp, two services that call each other
  (`examples/sso-*.json`, `tests/ex-sso.sh`): full OIDC login with curl,
  token exchange pod-to-pod through `COLONY_SVC_IDP`, and the start-order rule.
- Docs: the app is PID 1 in its jail, so a SIGTERM sent to it directly is
  ignored unless it handles it; colony stops tear the jail down in ~1 s with
  no drain period. Corrected the poche section, which claimed a drain.

- Example: poche as a colony service (`examples/poche.json`,
  `tests/ex-poche.sh`): five long-poll watchers held through the service
  proxy, woken by one write; a SIGKILLed backend ends held client
  connections at once, and a colony stop cuts them within about 1 s.

- Example: vigie as a colony service (`examples/vigie.json`,
  `tests/ex-vigie.sh`): secret, volume, 300-event parallel burst. Documents a
  limit it measured: behind colony's TCP service proxy every client is
  127.0.0.1; a front HTTP proxy with X-Forwarded-For is needed for
  client-IP-aware apps.

## v1.2.1 (2026-12-08)

- Example: grange as a colony service with a crash test (`examples/grange.json`,
  `tests/ex-grange.sh`): SIGKILL during writes, restart by colony, no
  acknowledged write lost.

- Example: bkn as a colony service (`examples/bkn.json`, `tests/ex-bkn.sh`):
  three secrets, a volume, an encrypted KV value, and admin-token rotation
  through `colony secret set`.

## v1.2.0 (2026-12-08)

- Volumes: `volumes: ["NAME:/dir[:ro]"]` mounts `$COLONY_HOME/volumes/NAME`.
  In a cluster a volume binds to its first node; the pod is pinned there and
  waits while that node is down instead of starting empty elsewhere.
  `colony volumes`, `colony volume release NAME`, `VolumeBound` and
  `VolumeReleased` events. Pods without volumes keep their generation (no
  rollout on upgrade).

- Example: machin-esetres as a colony service (`examples/esetres.json`,
  `tests/ex-esetres.sh`: REST + aws-cli SigV4 through the service port, data
  kept across restarts).
- `apply` rejects bind targets that cell cannot mount (anything but one
  top-level directory) with exit 85, instead of the instance failing
  with "rootfs assembly".

## v1.1.0 (2026-12-08)

nginx in spore VMs, as a colony service.

- `runtime: "spore"` accepts `expose` with `guest_port`. Inbound TCP goes
  through a reverse relay (`colony vmrelay`, started next to each VM): the guest
  keeps connections open to the node through `--tcp-allow`, and clients are
  paired with them.
- The guest init brings up eth0 and the connectors. The guest kernel gets
  spore's virtio-mmio device line and `acpi=off pci=off`.
- `guest/nginx-root.sh`, `examples/nginx-spore.json`, `tests/spore-nginx.sh`.

## v1.0.0 (2026-12-07)

M20: 1.0.

- The CLI, the pod spec, the HTTP API (`/v1/...`, `/_health`, `/metrics`) and
  the exit codes are frozen: later 1.x releases add, they do not rename or
  remove.
- CI (`.github/workflows/ci.yml`): pinned machin v0.150.0 and cell v1.0.0,
  build, the cli-spec-conformance gate, and the test suites.
- Benchmark re-run on a throwaway VM against k3s v1.37.3 (README, "1.0
  numbers"): 100 pods Running in about 2.7 s in cluster mode, where k3s had none
  Running after 60 s. `bench.sh` now measures cluster mode.
- ROADMAP: the spore sub-roadmap S0 is done; S1–S6, WireGuard and HA come
  after 1.0.

## v0.17.0 (2026-12-07)

M19: the spore spike (sub-roadmap S0).

- `runtime: "spore"` with `kernel` and `initrd`: a pod runs in its own KVM
  guest; jobs map the guest's exit to Succeeded or Failed.
- `guest/init` and `guest/mkguest.sh` build the guest initramfs.
- docs/spore-spike.md: measurements (about 5 s per guest with a distro kernel)
  and the go/no-go for the rest of the sub-roadmap.

## v0.16.0 (2026-12-07)

M18: the feedback and update specs.

- `colony feedback MESSAGE [-kind] [-context]` (relay-only, never fails).
- `colony update [--check|--force]`: hash-verified, smoke-tested, atomic swap
  with `.bak`, lock against concurrent updates.
- `colony install|uninstall [--prefix]`.
- The test suite runs in parallel (about 6 s).

## v0.15.0 (2026-12-07)

M17: backup and restore.

- `colony export [--with-secrets]` / `colony import -f FILE` (all-or-nothing
  validation).
- Durable writes (fsync + atomic rename) for pods, secrets and tokens.
- A restore drill in the test suite.
- `stop` escalates to KILL after 5 s instead of forgetting the process.

## v0.14.0 (2026-12-07)

M16: security.

- `colony serve --tls-cert/--tls-key`: native HTTPS. Clients verify the
  certificate; `SSL_CERT_FILE` trusts a private CA.
- Per-node join tokens: `colony token create|revoke|list`. A join token
  authenticates only that node's heartbeat. The server uses it to reach the
  node's log API.

## v0.13.0 (2026-12-07)

M15: Prometheus `/metrics` on the server (token-guarded): build info, nodes,
instances by state, ready instances, restarts.

## v0.12.0 (2026-12-07)

M14: remote logs. Node agents serve a token-guarded log API
(`--api-port`, default 7471); `colony logs INSTANCE [--tail N]` goes through
the server when `COLONY_SERVER` is set.

## v0.11.0 (2026-12-07)

M13: events. `colony events [PREFIX]` / `GET /v1/events/PREFIX`, recorded by
the server as JSONL with one 1 MiB rotation.

## v0.10.0 (2026-12-07)

M12: service discovery through `COLONY_SVC_<NAME>` env vars, injected at start.

## v0.9.0 (2026-12-07)

M11: readiness.

- Pod `ready` check; `get` shows `ready`.
- Services route only to ready instances; rolling updates wait for the new
  instance to be ready before replacing the next.
- Probes and ready checks see `PORT`.

## v0.8.0 (2026-12-07)

M10: maintenance.

- `colony cordon|uncordon|drain NODE` (`POST /v1/nodes/NAME/ACTION`).
- The scheduler skips cordoned nodes. A drain removes the node's assignments
  so its instances are placed elsewhere. `nodes` shows `cordoned`.

## v0.7.0 (2026-12-07)

M9: placement.

- Node labels (`--label k=v`, repeatable), shown by `colony nodes`.
- Pod `node_selector` and `max_per_node`, with `Pending` reasons.
- Replicas spread across nodes before balancing total load.

## v0.6.0 (2026-12-07)

M8: memory-aware scheduling.

- `mem` is now also a request. Nodes report `mem_capacity` (MemTotal, or
  `colony node --mem-capacity SIZE`), shown by `colony nodes`.
- The scheduler only places an instance where it fits. When nothing fits, the
  instance is `Pending` with a `reason`.
- A malformed `mem` is refused at apply (85).

## v0.5.0 (2026-12-07)

M7: jobs.

- `kind: "job"`: run to completion; `Succeeded` on exit 0, retries with backoff
  up to `backoff_limit` (default 3), then `Failed`.
- `every_s`: rerun a succeeded job after N seconds.
- `get` shows `exit_code` and `runs`; exit codes come from cell's
  `--status-file`. A spec change reruns a finished job.

## v0.4.0 (2026-12-07)

M6: config and secrets.

- Pod `env` (`KEY=VALUE`) and `secrets` (`ENV=secret-name`).
- `colony secret set NAME` (value on stdin) / `delete` / `list` (names only),
  local or against the server (`/v1/secrets`).
- Values are injected through a 0600 env file sourced by the launcher: not in
  argv, not in `get`. Secret files are 0600 in a 0700 directory.
- Nodes receive only the secrets their assigned pods reference.
- Rotating a secret changes the generation and rolls the pod. A missing secret
  shows as a `reason`.

## v0.3.0 (2026-12-07)

M5: the agent-first daemon spec.

- `colony serve` (alias `server`): loopback by default (127.0.0.1:7470),
  `COLONY_HOST`/`COLONY_PORT`, the listen line on stderr.
- `GET /_health` (open): `{"ok":true,"service":"colony","pid":N}`. `/healthz`
  stays as an alias.
- `colony daemon start|stop|status`: idempotent start that waits for a healthy
  answer from the exact child it spawned, stop that verifies the PID through
  `/_health` and refuses (110) to signal anything else, status with exit 3 when
  stopped.
- `serve` creates a token in `$COLONY_HOME/token` (0600) when `COLONY_TOKEN` is
  unset; the CLI reads it from there. The server never runs without one.
- `cli-spec-conformance` passes 34/34 checks (output, guide, daemon).
- Tests and image unpacking no longer delete directories recursively: test
  scratch lives under `/tmp/colony-tests`, and a failed image unpack is left in
  place.

## v0.2.0 (2026-12-07)

M4: images, and the agent-first output and guide specs.

- **Breaking: exit codes.** 1/2/3 become the cli-output-spec ranges: 80
  invalid arguments, 85 invalid spec, 90 not authenticated, 92 not found,
  100 server unreachable, 105 server error. Errors are typed JSON on stderr,
  and API errors carry the same shape.
- `help-json`, `guide [--human]` (an embedded agent-skill manual) and
  `version --json`. `cli-spec-conformance` passes 19/19 checks for output
  and guide.
- **Images**: `image` (a .tar.gz path or a URL with `image_sha256`) is verified,
  unpacked once per checksum, and mounted read-only at `/app` as the working
  directory. Failures show as a `reason` on a `Pending` instance.
- Success bodies now carry `"ok":true`.

## v0.1.0 (2026-12-07)

First release.

- **M0 local mode**: spec directory, reconcile loop, cell-jail pods, replicas,
  restart `always|never` with exponential backoff (100 ms → 10 s).
- **M1 cluster**: `colony server` (token auth, file-backed state, one scheduler
  goroutine placing instances on the least-loaded live node), `colony node`
  (1 s heartbeat; keeps running what it has when the server is unreachable),
  rescheduling after `COLONY_NODE_TIMEOUT_MS` (10 s), remote CLI, `colony nodes`.
- **M2 lifecycle**: exec liveness probes, spec generations (CRC-32), per-node
  rolling replace, `colony rollout`.
- **M3 services**: `expose` port proxied round-robin to all Running instances
  across nodes, `$PORT` allocation, `binds`.
- Fix (before release): pod and node name validation only checked the first
  character, so names containing `/` or `..` could reach file paths. Zombie
  detection was also never effective. Both came from reading `substr` as
  (start, length); it is [start, end).
