<p align="center"><img src="docs/icon.svg" width="112" alt="colony: seven cells in a honeycomb"></p>

# colony

A lightweight, k8s-shaped orchestrator in [machin](https://github.com/javimosch/machin)
whose pods are [cell](https://github.com/javimosch/cell) jails (≈4 ms each)
instead of containerd containers. A colony of cells. [spore](https://github.com/javimosch/spore)
KVM guests are a second runtime class, still a spike (M19).

**Status: v1.12.2 (M0–M21, cluster IPs and Ingress, cron schedules, taints and affinity, volume move, namespaces with quotas and scoped tokens, HA standbys, experimental majority election, `apply -f` Kubernetes YAML, the Kubernetes API for kubectl and helm, enforced limits, stateful and daemon pods, OCI images with storage and private registries, startup probes, cpu requests, `colony convert`; examples: esetres, bkn, grange, vigie, poche, portier + machin-idp, machin-vault).** Not
Kubernetes-compatible, no security review: 1.0 freezes the CLI, the pod spec and the HTTP API, it is not a security claim. Site: [javimosch.github.io/colony](https://javimosch.github.io/colony/). See [VISION](VISION.md),
[NORTH-STAR](NORTH-STAR.md), [ROADMAP](ROADMAP.md).

## Cluster mode (M1)

```sh
export COLONY_TOKEN=$(head -c 24 /dev/urandom | base64)   # same on every machine
colony serve --host 10.0.0.1                              # control plane (default 127.0.0.1:7470)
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
the partition heals. There is no fencing yet. 

## Install

Linux x86-64. colony runs every pod with [cell](https://github.com/javimosch/cell),
which must be on `PATH` on every node.

```sh
curl -fsSL -o colony https://github.com/javimosch/colony/releases/latest/download/colony-linux-amd64
chmod +x colony && sudo mv colony /usr/local/bin/
# cell: see https://github.com/javimosch/cell/releases (v1.2.0 or later)
```

The release binary is static (7.6 MB, most of it the OpenSSL that machin links
in). `./build.sh` makes a 120 KB dynamic build.

## VM pods with spore (M19 spike, services since v1.1)

`runtime: "spore"` runs the pod in its own KVM guest through
[spore](https://github.com/javimosch/spore) (`COLONY_SPORE` names the binary).
Since v1.1 a VM pod can also be a service. This runs nginx in
two KVM guests behind one colony service port
([examples/nginx-spore.json](examples/nginx-spore.json)):

```sh
guest/nginx-root.sh nginx-core_1.18.0-6ubuntu14.24_amd64.deb /tmp/ngx-root   # binary + its libs + config
guest/mkguest.sh /path/to/static/busybox /srv/colony/nginx-initrd.gz /tmp/ngx-root
colony apply -f examples/nginx-spore.json
```

spore guests can only open connections, not accept them. colony gets around
this with a **reverse relay**. The guest init keeps four connections open out to
the node (through spore's `--tcp-allow`), each already piped to `guest_port`
inside the VM. On the node, `colony vmrelay` pairs every client of the
instance's port with one of those connections. Services, readiness checks and
probes then work as for cell pods. On a laptop, two nginx VMs were ready about
4 s after `apply` (`tests/spore-nginx.sh`). Limits: one request per pooled
connection (nginx `keepalive_timeout 0`), at most four in flight per instance,
TCP only. spore needs `--isolate off` for this, which leaves the spore process
unconfined. `secrets`, `binds` and `image` are still refused for spore pods.
Native inbound forwarding in spore (sub-roadmap S4) would replace the relay.
Findings: [docs/spore-spike.md](docs/spore-spike.md).

## Config and secrets as files

```sh
colony config set app-conf < app.conf
printf %s "$KEY" | colony secret set tls-key
```

```json
{"name":"web","cmd":["./web","-c","/config/app.conf"],
 "files":["/config/app.conf=config:app-conf","/creds/tls.key=secret:tls-key"]}
```

`files` writes stored values as files in the jail, like Kubernetes ConfigMap
and Secret volumes:
- **Mounts:** each top-level directory (`/config`, `/creds`) is one read-only
  mount. A file needs at least one directory (`/config/app.conf`, not
  `/app.conf`).
- **On the host:** the rendered copies are owner-only (mode 0600).
- **Changes:** changing a referenced config or secret rolls the pod.
- **Missing values:** a missing value shows as the instance's reason in
  `colony get`.
- **Clusters:** the server sends each node only the values its pods use.
- **Storage:** configs share the secret store (mode 0600), so
  `colony export --with-secrets` includes them and a plain export does not.
- **Not supported:** spore pods. `tests/files.sh` covers local and cluster
  mode.

## Service names and client addresses

- **Names:** with a cell that has `--hosts-file`, a pod reaches a service by
  its pod name: `http://api:PORT` or `http://api.colony:PORT`.
- **Live addresses:** every jail sees `/colony/services.env` and
  `/colony/hosts`, read-only. They update as services come and go, with no
  restart. (`COLONY_SVC_*` variables are still set at start.)
- **Client IP:** `"expose_mode":"http"` makes the service proxy set
  `X-Forwarded-For` / `X-Real-IP` to the real client address and drop forged
  ones. It also sends one request per connection (`Connection: close`). The
  default `tcp` mode passes bytes untouched. `tests/net.sh` covers all of
  this.

## Cluster IPs, pod IPs and Ingress

- **Cluster IPs:** every exposed pod gets a stable service address in
  `127.77.0.0/16`. Every 127.x address is local on Linux, so each node's proxy
  listens on it without root, like kube-proxy. The service's name resolves to
  it, so two services can share one port: set `"port": 5432` and clients use
  `db:5432` while the node port (`expose`) stays unique. The cluster IP also
  answers on the `expose` port. Jails see Kubernetes-style
  `DB_SERVICE_HOST` / `DB_SERVICE_PORT` in `/colony/services.env`.
- **Pod IPs:** each running instance gets its own address in
  `127.78.0.0/16`, named `db-0`, `db-0.db` and `db-0.db.colony`, so a pod can
  reach one particular replica on the service port.
- **Ingress:** `colony agent --ingress-port 8080` (or `colony node
  --ingress-port 8080`) starts one HTTP listener on the node. Pods declare
  routes with `"ingress": ["shop.example/", "*.shop.example/", "/api"]`. The
  most specific host wins (exact, then `*.suffix`, then any), then the longest
  path prefix. A route with no ready backend gets 503 and no matching route
  gets 404. The proxy sets `X-Forwarded-For` and `X-Real-IP`. `convert` turns
  Kubernetes Ingress rules into these entries.
- **Limits:** these addresses are node-local loopback, so only host-network
  pods (cell `net: host`) use them. spore guests do not. There is no TLS at
  the ingress (terminate in front of it) and no network policies. Ports below
  1024 need the node to be allowed to bind them (root, or
  `net.ipv4.ip_unprivileged_port_start`).


**Ingress over HTTPS:**

```sh
colony node --ingress-port 8080 --ingress-tls-port 8443 --ingress-cert c.pem --ingress-key k.pem
```

- The node terminates TLS with that certificate, then routes the request
  like the plain Ingress.
- The app sees `X-Forwarded-Proto: https` and the real client address.
- That address travels in a header signed with the node's secret (a 0600
  file). A client can't forge it: client-sent forwarding headers are always
  dropped.
- One certificate per node: no SNI selection by host, and no ACME or Let's
  Encrypt. Kubernetes Ingress `tls` sections are still noted, not converted.


## kubectl (read-only)

```sh
colony serve --tls-cert server.crt --tls-key server.key
COLONY_SERVER=https://ctl:7470 colony kubeconfig --ca server.crt > ~/.kube/colony
KUBECONFIG=~/.kube/colony kubectl get pods -A
```

- Serve over https: kubectl sends no token over plain http, so it gets 401.
- Checked with kubectl v1.37.3: `get pods -A`, `get nodes`, `get ns`,
  `get pod NAME -o jsonpath=...`. The server answers kubectl's Table
  requests, so the columns match k3s (READY, STATUS, RESTARTS, AGE).

- The server answers the core `v1` Kubernetes API for pods, nodes and
  namespaces: `get`, `list` and `get NAME`.
- A scoped token (`colony access`) sees only its namespace's pods.
- Writes: `kubectl create`, `apply` (client-side and `--server-side`),
  `replace` and `delete` work for Deployments, StatefulSets, DaemonSets,
  Jobs, CronJobs, ConfigMaps and Secrets. Each object goes through the same
  conversion as `colony apply -f`, then through colony's own checks: spec
  validation, quotas and scoped tokens.
- A workload's ConfigMap and Secret references resolve against the objects
  already stored in its namespace.
- `kubectl edit`, `label`, `scale` and `patch` work through strategic
  merge, JSON merge and JSON patch, plus the `/scale` subresource for
  Deployments and StatefulSets.
- In strategic merge, lists of objects are merged by `name` (or
  `containerPort`, `mountPath`), and `$patch: delete` removes an item.
- `kubectl logs` (`-f`, `--tail`, `deploy/NAME`) and `kubectl get -w` work.
  Watches poll every 0.5 s and send ADDED, MODIFIED and DELETED events.
  `logs -f` ends when the pod goes away.
- `kubectl get events` and the events in `kubectl describe pod` are
  colony's own events, mapped to the Pod, Deployment or Node they concern.
- Deployments, StatefulSets and DaemonSets carry a live `status`, read from
  the running instances (ready, updated, available), and a
  `metadata.generation` that every write bumps. This feeds
  `kubectl rollout status` and the READY / UP-TO-DATE columns.
- `kubectl rollout history` and `rollout undo` work. Each distinct pod
  template of a Deployment is a revision, served as a ReplicaSet with an
  owner reference and a revision annotation.
- `kubectl exec` works over WebSocket (`v5.channel.k8s.io`, kubectl 1.30
  or later): stdin, stdout, stderr and the exit code. The command runs
  inside the pod's jail through `cell exec`, so it has the pod's
  namespaces, cgroup and environment, plus `no_new_privs` and the seccomp
  filter. `-it` gives a real pty (from `script` in the jail, which needs
  cell with a private devpts), sized and resized from kubectl's terminal.
  Scoped tokens need the `edit` role. Pods with `runtime: spore` are not
  supported.
- helm is tested with 3.16; a newer helm may fail to install (`the body must
  be a Secret object as JSON`).
- `helm install`, `upgrade`, `rollback`, `history`, `status`, `list` and
  `uninstall` work (`tests/helm.sh`). helm's release Secrets
  (`sh.helm.release.v1.NAME.vN`) are stored as sent: ConfigMaps, Secrets
  and ServiceAccounts may have dotted names, and such objects are kept but
  not turned into colony configs or secrets. Label selectors on stored
  objects support `=`, `!=`, `in`, `notin`, `key` and `!key`. Services
  are stored and folded into the pods they select (the expose port), and
  changing one re-applies the namespace's workloads. ServiceAccounts,
  PodDisruptionBudgets and NetworkPolicies are stored only (not enforced). PersistentVolumeClaims and Ingresses are stored and folded into the workloads that use them.
- **Containers run inside their image** when the server is started with
  `COLONY_VM_KERNEL=/path/to/vmlinuz` (nodes need KVM and spore): every
  container with an image becomes a spore VM booted from that image, using
  the image's entrypoint when the container has no command. The stock
  `helm create` chart and the Bitnami redis, postgresql and wordpress
  (+ mariadb, with its Ingress) charts install and run this way
  (`tests/helm-vm.sh`, needs Docker Hub; ~5 min). In a VM, colony also runs
  initContainers before the app (one with another image runs chrooted in
  that image's root, unpacked in the guest), keeps emptyDirs on a scratch
  disk made anew at each start (`medium: Memory` ones in RAM), shared by
  their subPaths, applies runAsUser/runAsGroup/fsGroup, mounts
  projected Secret/ConfigMap volumes and single-file subPath mounts, and lets
  VMs reach Services by name (spore carries each to its cluster IP). In a VM, mounts keep the
  chart's paths, ConfigMap `defaultMode`/`mode` execute bits apply, emptyDirs
  are on a scratch disk and the image root is a disk too (a fresh copy per
  start), so guest RAM is just the memory limit. Exec probes run inside the VM (over a second relay channel), with the container's env, user and a 1.5 s cap, so a liveness probe catches a hung app.
  Without `COLONY_VM_KERNEL`, a container's command runs on the
  node's own binaries, and a container with no command is refused with an
  error naming it and its image.
- Copying into a pod with `kubectl cp` needs `--no-preserve=true` when your
  user ID is not 1000 (tar in the pod cannot change ownership).
- `kubectl cp` works both ways (tar over exec; the pod needs `tar`, which
  the host's `/usr` provides to cell pods).
- `kubectl port-forward` works (kubectl 1.31 or later, which tunnels
  SPDY/3.1 in a WebSocket). Any port of the pod works, whatever its `net`
  mode: on the node, a small bash relay runs inside the pod's jail through
  `cell exec` and connects to `127.0.0.1:PORT` there. A connection ends when
  the pod closes its side. Scoped tokens need the `edit` role.
- If kubectl goes away before an `exec` command ends (Ctrl-C, a lost
  connection), the command's process group is killed in the pod.
- Checked with kubectl v1.37.3 (`tests/kubectl.sh`, which skips when
  kubectl is missing): `apply -f`, re-`apply`, `apply --server-side`, `get`,
  `label`, `scale`, `edit`, `patch --type=json`, `get -o yaml | replace`,
  `logs` (`-f`, `deploy/NAME`), `get -w`, `get events`, `describe pod`,
  `rollout status`, `rollout history`, `rollout undo`, `exec` (`-i`, `-it`), `cp`,
  `port-forward` and `delete -f`.
- colony serves a minimal OpenAPI v3. It declares server-side field
  validation, so kubectl validates nothing client-side; colony's own
  checks do that job.

## From Kubernetes YAML

```sh
colony apply -f app.yaml                           # like kubectl apply -f
helm template my ./chart | colony apply -f -       # stdin
colony delete -f app.yaml                          # its pods, configs and secrets
colony convert -f app.yaml                         # JSON: pods, configs, secrets, notes
colony convert -f app.yaml --dir out --with-secrets && sh out/apply.sh
```

`apply -f` and `delete -f` take Kubernetes YAML directly (a `.yaml` or
`.yml` file, or `-` for stdin). They convert it as below, check every
workload before writing anything, then write ConfigMaps and Secrets before
the pods that use them. `apply` returns the conversion notes, so what was
dropped is visible. This works locally and against a server.

`convert` reads Deployments, StatefulSets, DaemonSets, ReplicaSets, Pods,
Jobs, CronJobs, Services, ConfigMaps and Secrets. Every field it drops or
changes becomes a note, for example:
- sidecar containers;
- CPU limits;
- `emptyDir`;
- Ingress;
- a mount under `/etc` moved to a top-level directory (command arguments
  follow the move);
- a cron schedule that runs at fixed times and becomes an interval.

Two notes matter most:
- **Ports:** an exposed app must listen on `$PORT`.
- **Images:** images are not pulled.

The YAML reader is a subset: block and flow style, quoted and block scalars,
several documents per file, but no anchors, aliases or tags.
`tests/convert.sh` converts a manifest set and runs the result.

## OCI images (spore VMs)

```json
{"name":"web","runtime":"spore","kernel":"/boot/vmlinuz","oci":"nginx:1.27-alpine",
 "mem":"256M","expose":8080,"guest_port":80,"net":"host"}
```

A spore pod with `oci` runs an image from a public registry as a KVM guest.
The node does the following:
1. **Pulls** the image. It gets a bearer token if the registry asks for one,
   picks this machine's architecture from the index, and checks every blob
   against its digest. Blobs are cached.
2. **Flattens** the layers inside a cell jail and applies whiteouts. Symlinks
   in the image therefore cannot reach the host.
3. **Boots** the result with colony's guest init.

While this runs, `colony get` shows "pulling image". The image's entrypoint,
cmd, env and working directory apply. A pod `cmd` replaces the entrypoint and
cmd together.

**Storage:** an `oci` pod can have the following:
- **Up to four volumes:** each is an ext4 disk image, `volumes/NAME.img` on
  the node, made once (sparse) with `volume_mib` (default 1024). They are kept
  across restarts and pinned to their node like any volume. A pod with volumes
  runs one replica because its VM locks each disk. More than one volume needs
  a spore that takes several `--disk` flags.
- **Secrets** (as env) and **`files`**: they go in a small archive appended to
  the guest's initrd, never on the kernel command line, which any host user
  can read with `ps`.

When colony stops an `oci` pod, the guest's app gets SIGTERM, then the guest
syncs and unmounts the disk, all within colony's 5 s stop window. A real
`redis:7-alpine` with a volume kept its data across a delete and a new start.

```json
{"name":"redis","runtime":"spore","kernel":"/boot/vmlinuz","oci":"redis:7-alpine",
 "volumes":["redis-data:/data"],"volume_mib":2048,
 "cmd":["redis-server","--appendonly","yes","--dir","/data"],
 "expose":6379,"guest_port":6379,"net":"host"}
```

**Private registries:**

```sh
printf %s "$USER:$TOKEN" | colony registry set ghcr.io
colony registry list          # hosts and users, never passwords
```

- **How the login is used:** a registry that asks for a Bearer token (Docker
  Hub, GHCR) gets the login on the token request. A registry that asks for
  Basic auth (a self-hosted `registry:2` with htpasswd) gets it on every
  request.
- **Where it is kept:** logins live in the secret store, are owner-only and
  never go on a command line.
- **Clusters:** a node receives only the logins for the registries of the
  pods it runs.

**Limits:**
- No `binds` for `oci` pods.
- A disk volume (`NAME.img`) and a directory volume used by cell pods are
  different things: use separate names.
- The node needs `mkfs.ext4`, a static busybox (`COLONY_BUSYBOX`) and a cell
  that has `--tmp-mib`.

`colony pull IMAGE` fetches ahead of time. `tests/oci.sh` runs against a local
registry. The real `nginx:1.27-alpine` from Docker Hub was checked by hand.

## High availability (primary + standbys)

```sh
colony serve --port 7470                                              # ctl1: primary
colony serve --port 7470 --follow http://ctl1:7470 --promote-after-ms 5000   # ctl2: standby
export COLONY_SERVER=http://ctl1:7470,http://ctl2:7470                # nodes and CLI
colony ha                       # role and epoch of each listed server
colony promote http://ctl2:7470 # take over by hand
```

- **Old primary as standby:** a server with state that was never a standby
  refuses `--follow`; add `--discard-state` (the state is moved aside).
- **Copying state:** a standby copies the primary's state every 500 ms:
  pods, assignments, volume bindings, secrets (kept owner-only), tokens,
  quotas, access and addresses. It answers everything else with 503. Both
  servers need the same cluster token.
- **Failover:** nodes and the CLI try the listed servers in order and use
  the first primary. When the primary has been unreachable for
  `--promote-after-ms`, the standby promotes itself with a higher epoch.
  Running instances are not restarted: nodes keep them and report them to the
  new primary.
- **Fencing:** a node remembers the highest epoch it has seen. An old primary
  that comes back is told it is stale by the first heartbeat, then answers
  503.
- **Limits:**
  - Promotion is by timeout, not by quorum. If the standby can't reach the
    primary but the nodes can (a split), it still promotes. The nodes then
    fence the old primary, and writes made there since the standby's last
    copy (at most 500 ms) are lost.
  - A CLI write can reach a returned old primary before a node fences it
    (one heartbeat interval).
  - `colony promote` on a standby while its primary still runs makes the
    nodes fence that primary.

### Majority election (three servers) — experimental

Experimental: tested with local servers and injected faults only. What it does
and does not guarantee is listed in the CHANGELOG (v1.12.0); in short: one
primary per term, no stale primary serving, and with `--sync-writes` durable
volume placement; everything else is still async (the last ~500 ms may be lost)
and this is not etcd-level HA.

```sh
# on each of ctl1..ctl3 (own URL in --advertise, the other two in --peers).
# The FIRST time, add --bootstrap on one server only: the one whose state to
# keep (ctl1 when upgrading a single server). Start the others empty.
colony serve --port 7470 --advertise http://ctl1:7470 --peers http://ctl2:7470,http://ctl3:7470
export COLONY_SERVER=http://ctl1:7470,http://ctl2:7470,http://ctl3:7470
colony ha                       # role, term, lease and warnings of each server
```

- **Joining:** nothing is ever overwritten without saying so. A server with
  state of its own that is not a member refuses to start; `--discard-state`
  moves that state to `<state>/aside/` and joins. If every server of a group
  loses its disk but one new one, it has no copy of the state and will not lead.
- **Election:** the servers elect one primary by majority, with terms (the
  epoch) and votes that survive a restart. A server never promotes without a
  majority, so a server cut off from the others stays a standby however long
  it waits. `colony promote` is refused in this mode.
- **Lease:** the primary needs a majority to acknowledge it every few hundred
  ms, and checks this on **every request**. A primary that was frozen (paused,
  suspended) past its lease refuses its first request after it resumes (503)
  and steps down when it hears the newer term. Voters also refuse to vote while
  they hear a live leader, so a flapping node cannot force elections.
- **Timeouts:** `--lease-ms` (default 2000) and `--election-ms MIN-MAX`
  (default 3000-5000, jittered). `colony ha` and the server warn when the lease
  is not shorter than the minimum election timeout.
- **`--sync-writes` (step 2a):** volume placement (which node holds a volume,
  moves, deletes, snapshot orders) goes through a replicated log and is
  acknowledged only once a majority has it on disk, so a bound volume is never
  lost on failover while a majority survives. Without a majority the write
  gets a 503, which means "unknown" (retry: the entry may still be finished by
  the next leader). A server refuses to start with it if a listed peer is an
  older colony without `/v1/append`. `colony ha` shows the log (last, commit,
  applied, ready). A new leader serves nothing until its first entry commits.
- **What this is not:** everything else (pods, secrets, tokens, ...) is still
  copied asynchronously, so a failover can lose the last ~500 ms of
  acknowledged writes to it (step 2b, open). It prevents two primaries
  serving at once; it is **not etcd-level HA** (writes are not
  majority-acknowledged; see docs/ha-quorum.md, step 2, still open).
  `tests/quorum.sh`.

## Namespaces and quotas

```sh
colony quota set team-a --pods 10 --mem 4G --cpu 2
colony get -n team-a          # only that namespace's instances
colony namespaces             # each namespace: pods, instances, quota
colony namespace delete team-a
```

- A pod's `"namespace"` field groups it (default `default`). A service is
  also named `NAME.NS` and `NAME.NS.svc.cluster.local` in the jails' hosts.
- A quota caps a namespace's instances, memory and CPU, summed over its
  pods. `apply` refuses a pod that would exceed it. Under a memory or CPU
  quota every pod must set `mem` or `cpu`. Quotas are kept in `export`.
- `namespace delete` removes the namespace's pods and its quota.
- `colony convert` keeps `metadata.namespace` and turns a `ResourceQuota`
  into a `colony quota set` line in the notes.

**Scoped tokens (access control):**

```sh
colony access create dev-a --namespace team-a --role edit   # prints the token once
colony access list            # names, namespaces, roles; never tokens
colony access revoke dev-a
COLONY_TOKEN=cns_... colony access whoami
```

- **view:** the namespace's instances, rollouts and logs. `get` shows only
  that namespace, whatever `-n` asks for.
- **edit:** also applies and deletes the namespace's pods, and writes its
  secrets and configs. It cannot take a pod name held by another namespace.
  Its pods cannot use `binds`, `tolerations`, `priority` or a spore kernel,
  and every secret, config and volume they use must be named `NS-...`.
- Everything else (nodes, export, events, tokens, other namespaces) needs
  the cluster token and answers 403.
- The server keeps only the sha256 of each token. Scoped tokens are not in
  `export`: issue them again after a restore.

**Limit:** pod names are unique across the whole cluster, not per namespace.

## Volumes

```json
{"name":"db","cmd":["./db","--data","/data"],"volumes":["dbdata:/data"]}
```

A volume is a directory on the node, `$COLONY_HOME/volumes/NAME`, mounted at a
top-level path in the jail (`:ro` for read-only). In a cluster the volume binds
to the node where it is first placed. From then on the pod runs only on that
node. If the node goes down the instance waits, with the reason shown in
`colony get`, rather than starting empty somewhere else. It comes back with its
data when the node returns (`tests/volumes.sh`). 

**Managing volumes:**
- `colony volumes` lists each volume with its node, size (KiB, refreshed
  every 30 s) and the instances that use it.
- `colony volume move NAME --to NODE` copies a volume to another node. Its
  pods stop first. The sending node packs the data, and the receiving node
  pulls it over the node API, checks its sha256, then swaps it in. The binding
  and the pods follow, and the old copy is removed. Both nodes must be Ready.
  `tests/volops.sh` checks that the data arrives intact and the pod resumes
  with its history.
- `colony volume delete NAME` removes the data. It is refused while any pod
  uses the volume. Links inside the volume are removed, never followed.
- `colony volume release NAME` drops only the binding: the data stays on the
  old node, and the next placement starts empty.

**Size limits:** `"volume_sizes":["data=1G"]` caps a volume (like a
PVC's storage request; `colony convert` maps it). The agent measures limited
volumes every second. Past the size, the instance is killed at once and kept
stopped with reason `VolumeFull` until space is freed or the size is raised.
The limit is checked, not a filesystem quota: a pod can overshoot it by
about one second of writes (17M for a 5M limit at 10 MB/s in
`tests/volsize.sh`). An `oci` pod's disk size is `volume_mib`.

**Snapshots:**

```sh
colony volume snapshot data --name before-upgrade
colony volume snapshots [data]
colony volume restore data --from before-upgrade   # the volume's pods must be gone
colony volume snapshot-delete data --name before-upgrade
```

- A snapshot is taken on the node that holds the volume: a tar of a
  directory volume, or a sparse copy of an `oci` disk, with its sha256.
- The instances using the volume are paused (SIGSTOP) while it is packed and
  resumed afterwards, so the copy is one point in time. `tests/snapshots.sh`
  checks that a live counter is never torn.
- Restore checks the sha256 and swaps the volume in. It is refused while any
  pod uses the volume.
- In a cluster the server queues the operation for the holding node and
  emits `SnapshotDone` or `SnapshotFailed`.
- `colony volume snapshot-copy data --name S --to n2` copies a snapshot to
  another node (sha256-checked).
- If the holding node is lost, `colony volume restore data --from S --node
  n2` rebinds the volume to n2 and restores it there. The volume's pods are
  held until the restore is done, then start on n2. When the lost node comes
  back, its stale copy is removed. `tests/snapcopy.sh` runs this case.
- Snapshots don't follow `volume move`. Without `snapshot-copy`, a snapshot
  lives only on the node that took it.

**Sub-directories and scratch space:**
- `"volumes":["data/conf/app:/conf"]` mounts one sub-directory of a volume
  (like `subPath`). It is not available for `oci` disk volumes.
- `"scratch":["/cache"]` is an empty directory for each start of an instance,
  removed when the instance stops (like `emptyDir`). `colony convert` maps
  `emptyDir` to it.

Not done: replication, quotas, and moving a volume off a node that is down
(the data is on that node).

## Example: machin-esetres (S3-compatible object store)

[machin-esetres](https://github.com/javimosch/machin-esetres) as a colony
service ([examples/esetres.json](examples/esetres.json)): the binary is bound
read-only, the data directory read-write, and readiness is `/healthz`.
`tests/ex-esetres.sh` checks the whole path through the service port: bearer
PUT/GET, a 401 on a wrong token, objects kept across an instance restart, and
a real `aws s3 cp` up and down with SigV4 (access key = bucket, secret = bucket
token).

```sh
machin-esetres -d /srv/esetres/data bucket create media   # prints the bucket token once
colony apply -f examples/esetres.json
aws --endpoint-url http://NODE:9000 s3 cp file.pdf s3://media/file.pdf
```

The objects live in the volume `s3data` (below), so the store stays on one node
and survives restarts. Create the bucket in the volume directory on that node
(`$COLONY_HOME/volumes/s3data`).

## Example: bkn (backend core over SQLite)

[bkn](https://github.com/javimosch/bkn) as a colony service
([examples/bkn.json](examples/bkn.json)). Its admin token, auth secret and
encryption key are colony secrets, and the database is in the volume `bkndata`.

```sh
openssl rand -hex 32 | tr -d '\n' | colony secret set bkn-admin   # same for bkn-auth, bkn-enc
colony apply -f examples/bkn.json
curl -H "Authorization: Bearer $ADMIN" -d '{"title":"hi"}' http://NODE:7799/v1/store/app/notes
```

`tests/ex-bkn.sh` checks the following through the service port:
- a store write and read
- an encrypted KV value, which is not stored in plain text on disk
- a refusal without the token
- that no token appears in any process argv
- token rotation: `colony secret set bkn-admin` rolls the pod, the new token
  works, the old one is refused, and the data is still there

## Example: grange (document database), crash test

[grange](https://github.com/javimosch/grange) as a colony service
([examples/grange.json](examples/grange.json)). The token comes from the colony
secret `grange-token` (through `GRANGE_TOKEN`, never in argv), and the database
lives in the volume `gdata`. `tests/ex-grange.sh` keeps a writer putting
documents and kills the database with SIGKILL partway through. colony restarts
it, and every acknowledged write must still be readable. In repeated runs, all
of 312–361 acknowledged writes survived each time. The count can be one higher
than the acknowledged writes: a write was committed but its reply was lost in
the kill. Known issue: grange prints its token in its startup log line, so the
secret ends up in the instance log (`colony logs`).

## Example: vigie (analytics), and the client address

[vigie](https://github.com/javimosch/vigie) as a colony service
([examples/vigie.json](examples/vigie.json)): the admin token is a colony
secret and the SQLite database lives in a volume. `tests/ex-vigie.sh` sends a
burst of 300 events from 8 parallel clients through the service port and none
are lost. The data is still there after a rolling update.

**Limit: colony's service proxy is plain TCP, so the app sees every client as
127.0.0.1.** In the test, three visitors from three different source addresses
counted as **one** visitor. Any app that uses the client IP (visitor counts,
rate limits, geo, audit logs) needs a front HTTP proxy (Traefik, Caddy, nginx)
that sets `X-Forwarded-For`, and the app must trust it. For vigie that means
`VIGIE_TRUST_PROXY=1`, which the example sets; with it the same three visitors
count as three. Without a front proxy, leave `VIGIE_TRUST_PROXY` unset, or any
client can forge its address.

## Example: poche (headless CMS), long-poll through the proxy

[poche](https://github.com/javimosch/poche) as a colony service
([examples/poche.json](examples/poche.json)). poche embeds the grange engine,
so it is one pod with its data in a volume. Set it up with poche's own CLI
against the volume directory (`POCHE_DB=$COLONY_HOME/volumes/pdata/poche.data
poche init`, then schemas, roles and users) before the first start.
`tests/ex-poche.sh` checks REST with a role token and long-poll `/watch`
through the service proxy: five watchers held at once all wake about 12 ms
after one write. If poche is killed with SIGKILL, a held watcher ends at once
(empty reply), so a client never hangs on a dead backend.

When colony stops or replaces the instance (delete, rolling update), held
watches are cut about 1 s later: colony signals the `cell` process, which tears
the jail down without a drain period. Clients must reconnect with their last
`seq`, which `/watch` is built for.

## Example: portier + machin-idp, two services that call each other

[portier](https://github.com/javimosch/portier) (SSO broker) and
[machin-idp](https://github.com/javimosch/machin-idp) (OIDC provider) as two
colony services ([examples/sso-idp.json](examples/sso-idp.json),
[examples/sso-portier.json](examples/sso-portier.json)). Each has its own
secrets and volume. portier reaches machin-idp through `COLONY_SVC_IDP`, the
address colony gives every pod. In `tests/ex-sso.sh` a whole login runs with
curl: portier sends the user to machin-idp, a headless login returns a code,
portier exchanges it with machin-idp server to server, and the app receives
the identity from a one-time code.

**Start order matters.** colony sets service addresses when a pod starts and
does not update them later. In the test, portier started before machin-idp had
no `COLONY_SVC_IDP` until it was restarted. Apply the service a pod depends on
first, or restart the dependent pod once the other is up.

## Example: machin-vault, a scheduled backup of another pod's volume

[machin-vault](https://github.com/javimosch/machin-vault) as a scheduled job
([examples/vault-backup.json](examples/vault-backup.json)): `kind: job` with
`every_s`, grange's volume mounted read-only at `/src`, and encrypted backups
in its own volume. Two pods can share a volume, so in a cluster the backup job
is placed on the node that holds `gdata` (checked in `tests/volumes.sh`). The
encryption password is a colony secret. The job writes it into a config in the
jail's private `/tmp` (tmpfs), so it never reaches a volume or a log.
`tests/ex-vault.sh` checks:
- runs on schedule
- deduplication while the source is unchanged
- a new artifact after new writes
- no plain text in the store
- a restore into a fresh directory that contains every document

A tar of a database that is still writing is only as safe as a crash of that
database. grange's write-ahead log is crash-safe, which makes this acceptable
for grange. For other databases, use their dump tool (machin-vault's
`postgres`, `mysql` and `mongo` kinds) instead of copying files.

## Feedback, update, install (M18)

```sh
colony feedback "rollout stuck on n2" -kind bug -context "drain during rollout"
colony update --check      # exit 5 when a newer release exists
colony update              # verify sha256, smoke-test `version --json`, swap, keep colony.bak
colony install [--prefix DIR]    # copy this binary to ~/.local/bin/colony
colony uninstall [--prefix DIR]
```

`feedback` follows the relay-only variant of cli-feedback-spec. It posts to
`FEEDBACK_RELAY` (default https://feedback.intrane.fr; `off` disables it) and
never fails the caller. `update` follows cli-update-spec against GitHub
releases (`COLONY_UPDATE_URL` overrides the base). The version it compares is
the binary's `sha256[:12]`, not the semver. It has no passive nudge.

## Backup and restore (M17)

```sh
colony export > backup.json                  # pods + cordons
colony export --with-secrets > full.json     # + secrets and join tokens: store it like a secret
colony import -f full.json                   # validates everything first, then writes
```

Pod, secret and token files are written durably: temp file, fsync, rename,
fsync of the directory. `tests/restore.sh` is the drill: export, start an empty
server, import, and check that the node runs the same instances with no
duplicates. A stopped instance that ignores TERM is killed after 5 s.

## TLS and join tokens (M16)

```sh
colony serve --host 10.0.0.1 --tls-cert server.crt --tls-key server.key
export COLONY_SERVER=https://10.0.0.1:7470 SSL_CERT_FILE=ca.pem   # trust a private CA
colony token create n1      # {"token":"..."}: give it to node n1 as COLONY_TOKEN
colony token revoke n1
colony token list
```

The server terminates TLS itself, and clients verify the certificate (exit
100 when it is not trusted). A join token is valid only for the heartbeat of
the node it was issued for: it cannot read pods or secrets, nor heartbeat as
another node. The admin token still works everywhere. The node log API (M14)
is plain HTTP guarded by the node's token; keep it on the private network.

## Metrics (M15)

`GET /metrics` on the server returns Prometheus text and needs the bearer
token (Prometheus: `authorization: {credentials_file: ...}`):
`colony_build_info`, `colony_nodes{state}`, `colony_instances{pod,state}`,
`colony_instances_ready{pod}`, `colony_restarts_total{pod}`.

## Remote logs (M14)

With `COLONY_SERVER` set, `colony logs web-0 [--tail N]` asks the server, which
asks the node that runs the instance. Each node agent serves a small
token-guarded API on `--addr`:`--api-port` (default 7471, `0` turns it off).
The server must be able to reach it. It serves `/_health` (open) and
`/v1/logs/INSTANCE` only.

## Events (M13)

`colony events [PREFIX]` returns the server's last 200 events as JSON, newest
last, optionally only objects starting with PREFIX:
`{"at":ms,"type":"Normal|Warning","reason":"Scheduled","object":"web-0","message":"placed on n1"}`.
Reasons: Applied, Deleted, Scheduled, Unschedulable, NodeReady, NodeLost,
NodeCordoned, NodeUncordoned, NodeDrained, Restarted, Ready, Succeeded,
Failed. They live in `server/events.jsonl` (one rotation at 1 MiB).

## Service discovery (M12)

Each pod starts with `COLONY_SVC_<NAME>=host:port` for every service the node
knew at that moment (name upper-cased, `-` and `.` become `_`), e.g.
`COLONY_SVC_MY_API=127.0.0.1:8080`. The values are fixed for the life of the
instance; a service created later shows up after the next restart or rollout.
No DNS.

## Readiness (M11)

`"ready":["curl","-sf","http://127.0.0.1:$PORT/ready"]` runs on the node every
`probe_every_ms` (wrap it in `sh -c` to expand `$PORT`; colony sets it). Until it
exits 0, an instance is `Running` with `ready: false`. Services do not send it
traffic, and a rolling update does not replace the next instance. Liveness
(`probe`) restarts; readiness only gates. Pods without `ready` are ready once
they start.

## Maintenance (M10)

```sh
colony cordon n2     # no new instances on n2; running ones stay
colony drain n2      # cordon + move n2's instances elsewhere
colony uncordon n2   # schedulable again (nothing moves back by itself)
```

`colony nodes` shows `cordoned`. During a drain, the old instance stops once
the node's next heartbeat arrives, so for about one interval an instance can run
on two nodes at once.

## Placement (M9)

Nodes carry labels: `colony node --name a --label zone=eu --label disk=ssd`.
A pod can require labels with `"node_selector":["zone=eu"]` (all must match)
and cap its density with `"max_per_node":1`. Replicas of one pod are spread
across matching nodes first, then total load decides. When nothing matches,
`reason` says which rule failed.

More placement rules:
- **Taints and tolerations:** `colony node --taint gpu=true:NoSchedule`
  keeps pods off a node unless they declare `"tolerations":
  ["gpu=true:NoSchedule"]`. A toleration may leave out the value or the
  effect, and `"*"` tolerates every taint. A `NoExecute` taint also evicts
  running instances that do not tolerate it (event `Evicted`), and they are
  placed elsewhere. Daemon pods follow taints too.
- **Affinity and anti-affinity:** `"anti_affinity": ["web"]` keeps an
  instance away from nodes that run `web`; naming the pod itself spreads its
  replicas one per node. `"affinity": ["cache"]` places it beside `cache`.
  `"topology": "zone"` widens "the same node" to "the same value of the node
  label `zone`".
- **Preferences:** `"prefer": ["disk=ssd"]` picks nodes with those labels
  when several fit, without requiring them.
- **Priority:** `"priority": 10` places higher-priority instances first when
  room is short. There is no preemption: running instances are never evicted
  for priority.
- `convert` maps tolerations, node affinity (required `In` with one value,
  and preferred), anti-affinity against a pod's own replicas, and
  PriorityClass values.
- Pods are read in name order, so placement is repeatable.

## Resources (M8)

A pod's `mem` (for example `"256M"`) is both its cgroup memory cap and its
**request**. Each node reports a memory capacity, its `MemTotal` by default or
`colony node --mem-capacity 4G`. The scheduler places an instance only on a node
where the requests already placed there plus this one fit, then picks the node
with the fewest instances. When no node fits, the instance stays `Pending` with
`reason: no node has 256M of memory free` and is placed as soon as room appears.
Pods without `mem` request nothing.

A pod's `cpu` (cores: `"0.5"`, `"2"` or `"500m"`) works the same way: it is a
request against the node's cpu capacity (its core count, or `colony node
--cpu-capacity 4`), giving `reason: no node has 500m cpu free` when nothing
fits. For cell pods it is also passed to `cell --cpu` as a `cpu.max` cap. That
cap only holds where the cpu cgroup controller is delegated to the node's user
(often only `memory pids` are): otherwise cell warns and the pod runs
uncapped, still counted by the scheduler. spore pods get scheduling only.


**Limits are enforced, not only scheduled.** The kernel cap (cell's
`memory.max` / `cpu.max`) applies where the cgroup controllers are
delegated. Where they aren't (common for rootless hosts), the agent enforces
them from user space every 100 ms:
- **CPU:** an instance's process tree earns `cpu` x elapsed time of CPU.
  Past that budget the tree is paused (SIGSTOP) until it has earned it back,
  like `cpulimit`. A busy loop with `cpu: 200m` measured 20% of a core.
- **Memory:** a tree whose resident memory passes `mem` is killed, restarted
  by its restart policy, and `get` shows `OOMKilled` as the reason. Spore VMs
  are exempt: `mem` is already their guest RAM.

`tests/limits.sh` checks both.

## Stateful and daemon pods

`"kind": "stateful"` is colony's StatefulSet:
- **Stable names:** replicas are `db-0`, `db-1`, ... and scale-down removes the
  highest first.
- **Ordered start:** `db-1` starts (and in a cluster, is placed) only once
  `db-0` is Running and ready. Until then its reason says what it waits for.
- **A volume per replica:** `"volumes": ["data:/data"]` gives `db-0` the volume
  `data-db-0`, pinned to the node it first ran on, as Kubernetes names it.
  Volumes stay after scale-down.
- **Each replica's address:** besides `COLONY_SVC_DB`, `/colony/services.env`
  has `COLONY_SVC_DB_0=host:port` for every running replica (with `expose`).

`"kind": "daemon"` is colony's DaemonSet: one instance on every Ready,
uncordoned node matching `node_selector`, named `agent-<node>`; `replicas` is
ignored. A node that joins gets one; a cordoned or lost node's instance goes
away. Its volumes are per instance (`cache-agent-n1`), so each stays on its
node. With the local agent there is one instance, `agent-local`.

`convert` maps StatefulSets (with `volumeClaimTemplates`) and DaemonSets to
these.

## Jobs (M7)

```json
{"name":"backup","kind":"job","cmd":["./backup.sh"],"backoff_limit":3,"every_s":3600}
```

A `kind: "job"` pod runs each replica to completion. Exit 0 gives `Succeeded`.
A non-zero exit is retried with backoff up to `backoff_limit` times (default 3),
then the instance is `Failed`. `get` shows `exit_code` (from cell's status
file) and `runs`. With `every_s`, a succeeded job runs again that many seconds
after it finished: a simple interval. Changing the spec reruns a finished
job. Jobs cannot `expose` a port.

**Cron schedules** (CronJob):

```json
{"name":"report","kind":"job","cmd":["./report.sh"],
 "schedule":"0 3 * * 1-5","tz":"Europe/Paris","concurrency":"Forbid"}
```

- **Syntax:** five fields (minute hour day month weekday) with `*`, lists,
  ranges and steps, or `@hourly`, `@daily`, `@weekly`, `@monthly`, `@yearly`.
  When day and weekday are both set, either matches, as in standard cron.
- **Zone:** `tz` is `UTC` (the default, as in Kubernetes), `local`, or a zone
  name.
- **When it runs:** never on apply, only when a scheduled minute arrives.
  Missed minutes within 7 days (the agent was down) give one catch-up run.
  A failed run is retried within `backoff_limit`; the next scheduled time
  runs regardless.
- **Overlap:** `concurrency: Forbid` (default) skips a run while the last one
  is still going; `Replace` stops it and starts a new one.
- **Check a schedule:** `colony cron "0 3 * * 1-5" --tz Europe/Paris --count 5`
  prints the next run times.
- `convert` keeps a CronJob's `schedule`, `timeZone` and `concurrencyPolicy`.

## Config and secrets (M6)

```json
{"name":"api","cmd":["./api"],"env":["MODE=prod"],"secrets":["DB_PASSWORD=db-pass"]}
```

```sh
printf %s "$PW" | colony secret set db-pass   # value on stdin, never in argv
colony secret list                            # names only
colony secret delete db-pass
```

`env` entries are `KEY=VALUE`. `secrets` entries map an env name to a stored
secret. Secrets live in `$COLONY_HOME/secrets` (local) or on the server, in files
of mode 0600. The server sends a node only the secrets that its assigned pods
reference. Values reach the jail through a 0600 env file that the launching
shell sources, so they never appear on a command line, and `get` never shows
them. A changed secret value changes the spec generation, so rotation rolls
the pod. An instance whose secret is missing stays `Pending` with
`reason: secret not found: NAME`. Secrets travel in clear unless the server
runs with TLS (M16).

## Running the control plane (M5)

`colony serve` is the foreground server; it binds **127.0.0.1:7470** unless you
pass `--host`/`--port` (or `COLONY_HOST`/`COLONY_PORT`), and prints
`[serve] listening on ...` to stderr. `GET /_health` answers without auth:
`{"ok":true,"service":"colony","pid":N}`. Without `COLONY_TOKEN`, `serve`
creates a 192-bit token in `$COLONY_HOME/token` (mode 0600) and the CLI on that
machine reads it from there; give it to nodes as `COLONY_TOKEN`.

```sh
colony daemon start   # detached, log in ~/.colony/colony-7470.log, PID file ~/.colony/colony-7470.pid
colony daemon status  # exit 0 running, 3 stopped
colony daemon stop    # signals only a server whose /_health pid matches the PID file
```

`daemon stop` refuses (110) to signal a server it did not start, such as one
run by systemd. `colony node` has no HTTP endpoint yet, so it has no `daemon`
lifecycle: run it under your supervisor (systemd, tmux). `server` still works
as an alias of `serve`.

## Agent-first contract

colony follows the [agent-first CLI specs](https://cli-specs.intrane.fr), and
`tests/conformance.sh` runs `cli-spec-conformance` against every build
(output, guide and daemon specs: 34/34).

- stdout carries data only, as JSON. Errors are typed JSON on stderr:
  `{"ok":false,"error":{"code","type","message","recoverable","suggestions"}}`.
- The exit code always equals `error.code`: 80–89 fix the input, 90–99
  precondition (90 no or wrong token, 92 not found), 100–109 retry later
  (100 server unreachable), 110–119 bug.
- `colony help-json` is the command catalog, `colony guide` the embedded manual
  (`--human` for markdown), `colony version --json` the version.

## Images (M4)

```json
{"name":"web","cmd":["python3","app.py"],"image":"https://example.com/web.tar.gz",
 "image_sha256":"<64 hex>","net":"host","expose":8080}
```

`image` is a `.tar.gz`, either an absolute path on the node or an http(s) URL.
A URL needs `image_sha256`. The node downloads it with curl, checks the
checksum, unpacks it once into `$COLONY_HOME/images/<sha256>/`, and mounts it
**read-only at `/app`**, which is also the working directory. An image error
does not crash anything: the instance stays `Pending` and `get` shows the
`reason`. The image's checksum is part of the spec generation, so a new image
rolls out like any other change. These are app bundles run with the host's
`/usr`, not OCI images: no layers, no registry protocol, and the image cannot
bring its own libc.

## Services (M3)

```json
{"name":"web","cmd":["python3","/app/whoami.py"],"binds":["/srv/web:/app"],
 "replicas":4,"net":"host","expose":8080}
```

`expose` turns a pod into a service. Every node listens on that port
(`--svc-host`, default 127.0.0.1) and spreads TCP connections round-robin
over the pod's Running instances on **all** nodes. Instances get a node port in
`$PORT` (from 31000, or `COLONY_PORT_BASE`) and must listen on it. A backend
that refuses the connection is skipped. Backend lists refresh on every
heartbeat. Exposing requires `net: host`, because a `none` jail has only its
own loopback. `binds` maps host paths into the jail (`/host:/jail[:ro|rw]`,
read-only by default), which is how a pod gets its code until M4 brings images.

## Lifecycle (M2)

- **Liveness probe**: `"probe": ["curl","-sf","localhost:8080/health"]` is run
  on the node, outside the jail, every `probe_every_ms` (default 2000) with a
  2 s timeout. After `probe_fails` failures in a row (default 3), the instance
  is killed and restarted under the normal backoff.
- **Startup probe**: `"startup": [...]`, for slow starters. Until it passes
  once (checked every `probe_every_ms`), the liveness and readiness probes do
  not run and the instance is not ready. If it has not passed within
  `startup_timeout_ms` (default 60000), the instance is restarted. `convert`
  maps a Kubernetes `startupProbe` (period x failureThreshold).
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

## 1.0 numbers (2026-12-07)

Same kind of throwaway Debian 12 KVM VM on pve2 (2 vCPU, 2 GB RAM, 4 GB disk),
destroyed afterwards. colony v1.0 ran in **cluster mode**: `serve` plus one
`node` on the VM, with 1 s heartbeats (`bench.sh`). k3s v1.37.3 ran its default
install, with the busybox image pulled first and pods requesting 1m CPU / 1Mi
memory. Two runs each for colony, one for k3s.

| | colony v1.0 (server + node) | k3s v1.37.3 |
|---|---|---|
| 50 pods → Running | **2.1–2.2 s** | 45.7 s |
| 100 pods → Running | **2.6–2.8 s** | 0 Running after 60 s; 42 MB of memory left |
| node ready | first heartbeat (1 s) | 22.4 s after the install started |
| RSS with 100 pods | **5.1 MB** server + 3.5 MB node | 656–770 MB k3s-server + 122–219 MB containerd |

colony's time is now mostly heartbeat latency: the node learns its
assignments on its next heartbeat, and `get` sees them Running one heartbeat
later. Local mode (M0, below) has no such wait. colony still has no overlay
network, no OCI images and no HA control plane, so this is not like-for-like.
The k3s 100-pod run started 30 s after the 50-pod deployment was deleted.

## First numbers (2026-12-07, M0)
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

`tests/all.sh` runs the 20 suites under `tests/`, four at a time, each capped
at 30 s (about 17 s in all on a laptop). `tests/conformance.sh` runs
[cli-spec-conformance](https://github.com/javimosch/cli-spec-conformance)
(output, guide and daemon specs). `tests/spore.sh` needs /dev/kvm, a kernel and
the guest initrd, and says so when it skips. CI (`.github/workflows/ci.yml`)
builds with machin v0.151.0 and runs the conformance check and the suites.

## Limits (honest)
- server is a single point of control: no HA. TLS is native (M16), but the node log API is plain HTTP
- no fencing of partitioned nodes (see above)
- images are app tarballs run with the host's /usr, not OCI images: no layers or registry protocol
- an image download blocks that node's reconcile loop until it finishes (2-minute cap)
- networking: cluster and pod IPs are node-local loopback addresses served by each node's proxy, not a routed overlay; services are TCP only; listeners are not removed until the agent restarts; ingress is plain HTTP
- `net: host` jails share the node's network: the port isolation you would get from network namespaces is not there
- probes and ready checks run on the node, not inside the jail
- a cpu cap needs the cgroup cpu controller delegated to the node's user
- `runtime: spore` is a spike: jobs and workers only, about 5 s per guest with a distro kernel
- rolling replace is per node: across nodes, updates run in parallel

## Next
See [ROADMAP](ROADMAP.md).
