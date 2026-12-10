# HA step 2b: scope

Goal: with `--sync-writes`, no acknowledged control-plane write is lost on
failover while a majority survives (today only volume placement has this).

## 0. Blocker found while scoping: joining a group can erase state

Reproduced on e058c33: two empty servers started with `--peers` elect a primary;
a third server that holds pods and secrets then joins, becomes a standby,
mirrors the primary and **deletes its own pods and secrets**. This is in step 1
(no `--sync-writes` needed), so it blocks any release of the HA work. 2a has the
same gap for volume bindings made before the flag was turned on: they are not in
the log and never reach the other servers.

Fix:
- A group is created once, from one server: `--bootstrap` (it may hold state).
  It gets a cluster id. A server without the id never campaigns; it can vote.
- A server whose state is not from this group (another id, or no id and not
  empty) refuses to join and leaves its files alone.
- The bootstrap server's existing state is the log's base (snapshot at index 1),
  so followers receive it.
- Test: the reproduction above must keep A's files.

`--follow` (released) also mirrors and deletes; it should refuse a non-empty
state dir it has never followed from.

## 1. What moves into the log

| State | Decision |
|---|---|
| pods, secrets, configs, registry logins | logged |
| tokens, access | logged (a revoked token must not come back after a failover) |
| quotas, cordon | logged |
| kobj, khist (Kubernetes objects, rollout history) | logged |
| assign | **to decide**: losing it can re-place a running instance elsewhere. Recommended: logged |
| reason, lost, nodes, events | stay async: rebuilt from nodes |

About 30 write sites in server.src and kube.src (literal and variable paths).

## 2. Work beyond moving the writes

1. **Protocol version** on `/v1/append`. A 2a server skips operations outside
   its four directories but still acknowledges them: silent loss in a mixed
   group. Refuse by version.
2. **Transactions**: one apply of several objects (pods, configs, secrets) is one
   entry.
3. **Read-modify-write**: quota check then apply, namespace delete against a
   concurrent apply, Kubernetes resourceVersion updates need preconditions, as
   volumes do.
4. **Nested paths**: only `dir/name` is accepted today; khist is deeper.
5. **Secrets in the log**: `log/` 0700, entries 0600; a deleted secret stays in
   the log until compaction (document it or compact on secret delete).
6. **Cost**: every write spawns curl processes under one lock. Measure writes per
   second with a `helm install` before and after; set a budget before building
   anything faster. Snapshots grow with all of the state: the 5 s push limit and
   full-file snapshot need a size test.
7. **Guard test**: the 2a grep only sees literal paths. All state writes go
   through one function; the test rejects any other write call in server.src,
   kube.src and kpatch.src outside an allow-list.

## 3. Tests

Bootstrap/join (above); the chaos test extended to pods, secrets and token
revocation; a multi-object apply interrupted by kill -9 is all or nothing; mixed
version refused; secrets file modes; helm install with `--sync-writes`.

## 4. Order

1. Item 0 (bootstrap and join), then it is safe to release step 1 + 2a as
   experimental.
2. Protocol version, nested paths, guard test.
3. tokens/access/secrets, then pods/configs/quotas/cordon, then kobj/khist,
   then assign.
4. Cost measurement, chaos, release.

## Not closed by 2b

Static membership (no adding or replacing a server while running), clock
assumptions, tested on one machine only. Not etcd-level HA.
