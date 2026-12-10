# HA step 2b: scope

Status (v1.12.0): item 0 is done and released with steps 1 and 2a, marked
experimental. The rest of 2b has not been started.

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

## The chaos run where one server held 0 of 28 writes

Cause found by keeping every server's state on failure and tracing each change
of the applied index and logged directories (`COLONY_HA_CHECK=1`).

1. **Double seed (introduced in c95ac63, never in e058c33).** A new primary
   with an empty log was seeded by every request that arrived at once; each
   built its copy of the state outside the log lock. A late seed (`reset` +
   stale or half-written state) was appended after the primary was ready and
   erased acknowledged writes. Seen in a follower log (seeds at index 1 and 4);
   `tests/synclog-seed.sh` reproduced it 1 run in 3.
2. **Unlocked catch-up snapshot (in e058c33).** Heartbeat catch-up read the
   directories without the lock, so it could send a follower a half-applied
   state marked as complete. With 1, this is the likely way a server ended at 0.
   That last link is inferred: the original run kept no state.

Found while chasing it, also fixed:

- An install interrupted by a crash kept its old applied index over partial
  files (`tests/synclog-install.sh`). An install now zeroes the markers and
  removes eligibility first.
- `sl_lock` took over a held lock after 6 s, so a slow install could run beside
  another writer. It now gives up instead.
- A busy follower answered `last: 0`, which made the leader send a snapshot.

Still suspected, not fixed:

- A `reset` or install is not atomic for readers on the same server. Followers
  serve nothing, and a primary is not ready until its seed commits, so none of
  the readers found should see it.
- `serve` removes `log.lock` at start, assuming one process per state directory.
  Nothing enforces that.
- A server killed with a curl child still running may find its port held by the
  child on restart and exit with `bind_failed`. Not reproduced.

## Election churn

Measured with the same load on every build (3 servers, lease 700 ms, election
900-1500 ms, a follower frozen and the primary killed three times per run),
builds alternated. `e058c33` already held 7 to 9 elections per run more than
the kills required, and 9b23cd2 about 13.

Cause: a frozen or restarted follower raised the term before knowing whether it
could win; voters refused it, but the primary then saw the higher term and
stepped down, repeatedly. Fixed with a pre-vote: nothing changes anywhere
unless a majority would vote. Also, a heartbeat round now ends once a majority
has answered, catch-up runs in its own goroutine, and a follower never waits
for the log lock before answering.

A new group takes about 4 s to serve its first request (1.5 s before); only the
creator can campaign. Not investigated.

## Audit: decisions made outside the lock

Fixed:

| Path | Race |
|---|---|
| write (`st_tx_cas`) | role checked before waiting for the lock: a deposed primary appended under the new primary's term |
| append (follower) | sender's term checked before the lock: an old primary's entries taken and acknowledged |
| vote | log compared while an append could be changing it |
| catch-up, heartbeat | sent with whatever term was current, also by a deposed node |
| election win, term adoption | recorded without the vote lock: the term could go backwards |
| state mirror | an older copy could lower the stored term |
| compare-and-set without `--sync-writes` | no lock at all (also affects a single server) |

A leadership now has one term (`lead_term`), required by every primary action.
None of these were seen failing; they come from reading the code, and no test
forces them.

Left as is: cluster id adoption takes no lock (two groups beating one empty
server at the same instant), and `ha_promote` in `--follow` mode is by timeout
by design.
