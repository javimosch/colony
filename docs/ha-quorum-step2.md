# HA quorum, step 2: majority-acknowledged writes (design, for review)

Step 1 (docs/ha-quorum.md, built) gives one primary per term and a lease, but
state still reaches the standbys by an asynchronous copy every 500 ms. A
failover can therefore lose the last ~500 ms of **acknowledged** writes: a
client was told "applied", the primary died, the new primary never had it.
Step 2 closes that: a write is acknowledged only after a majority of servers
have it on disk. After step 2 the claim is "no acknowledged write is lost on
failover while a majority survives", the property etcd gives k3s.

Status: the file-operation log was accepted in review. It is built behind
`--sync-writes`, in two releases: **2a** (volume placement) first, then **2b**
(everything else). **2a is built** (`src/synclog.src`, `tests/synclog.sh`);
2b is not.

2a self-review (synclog.src): no `http_request` is used (every call is
`http_to`/curl with `-m`; `sl_lock` spins at most ~6 s); an entry is `fsync`ed
(`durable_write`) on the leader before it is sent and on a follower before the
follower answers; `log_commit` and `log_applied` are `fsync`ed; the term is
checked on `/v1/append` (older refused, higher adopted and persisted first) and
re-checked before a commit (`stepped down`); the lease is renewed before any
catch-up push; a snapshot install is not atomic, but a crash in it leaves
`log_applied` below the snapshot, so the leader sends it again.

2a findings worth keeping: (1) acks must count only if the follower reports
`last >= entry index`; an `ok` for an empty batch once let a leader commit
entries no follower held (found by the acknowledged-write test); (2) the new
leader's no-op has to commit before it serves or runs its scheduler, or it
acts on state older than its commit index; (3) a follower that missed entries
is caught up on heartbeats, not only on the next write; (4) concurrent
goroutines must not share scratch files in the HTTP helper. The snapshot
"queue" is the `vsnap/` markers; everything under `volumes/`, `vmove/`,
`vdelete/`, `vsnap/` is written only through `st_tx`.

## What has to be replicated

Colony's control-plane state is plain files under the server's state dir.

| Kind | Examples | Replicated synchronously? |
|---|---|---|
| Desired state | `pods/`, configs, `secrets/`, `tokens/`, `access/`, quotas, namespaces, `kobj/` (Kubernetes objects), `cordon/` | **yes** |
| Placement that guards data | `volumes/` (volume to node binding), `vmove`/`vdelete` markers, snapshot queue | **yes**: losing a binding can start a volume empty on another node |
| Derived, rebuilt from the nodes | `assign/`, `reason/`, `lost/`, live `nodes/` | no: the scheduler recomputes them and nodes re-report |
| Events | the event log | no: best effort, as today |

Today that is about 46 write sites (36 in `server.src`, 2 in `kube.src`, 8 in
`main.src`) and 19 removes, all through `write_file`, `durable_write` or
`remove` on `sdir()`; some are the derived paths above and stay as they are.

## Design: a small replicated log of file operations

Not Raft's general state machine: the operations are idempotent whole-file
puts and deletes, so the log needs no command semantics.

* **Entry** = `(term, index, ops[])`, where an op is `put PATH CONTENT` or
  `del PATH`, and `ops` is one transaction (a handler's several writes
  succeed or fail together).
* **Leader write path.** A handler does not write files directly any more; it
  calls `st_tx(ops)`:
  1. append the entry to the local log (`log/INDEX.json`, fsync);
  2. send `POST /v1/append {term, prev_index, prev_term, entries, commit}` to
     every peer **in parallel**, each bounded to 1 s (the `http_to` helper from
     the step 1 follow-up, never an unbounded call);
  3. when a majority (itself included) has acknowledged, advance `commit`,
     **apply** the ops to the state files, reply to the client;
  4. no majority within 2 s: reply 503 "no majority"; the entry stays
     uncommitted and is overwritten or finished by the next leader.
  The state files are written **after** commit, so a handler that fails on the
  majority has changed nothing visible (today's handlers write first; this is
  the main code change).
* **Commit rule (Raft 5.4.2).** The leader advances `commit` only by counting
  acks for entries **of its own term**. Entries from older terms commit
  indirectly, when a current-term entry after them commits: this is why a new
  leader's first act is the no-op. Counting acks for an old-term entry would let
  a later leader overwrite an entry the earlier leader had already treated as
  committed.
* **503 means "unknown", not "failed".** An entry that reached only a minority
  can still be finished by the next leader. A 503 "no majority" therefore tells
  the client nothing about whether the write took effect. `colony apply`,
  `delete` and the Kubernetes API handlers must stay idempotent so a client
  retry is safe (puts and deletes of whole objects already are; the retry path
  is tested).
* **Restart recovery.** State files are derived from the committed log. After a
  crash a server replays the log from its last applied index (stored with the
  state) up to the commit index, then rejoins. A half-applied entry is applied
  again, which is harmless because ops are idempotent.
* **Followers** append in order, reject a gap (`prev_index` mismatch, the leader
  backs up and resends, as in Raft), apply entries up to `commit`, and fsync
  the log before acknowledging.
* **Election safety.** A vote is granted only if the candidate's last
  `(term, index)` is at least as new as the voter's, replacing the step 1
  `(term, stamp)` comparison. So an elected primary has every committed entry.
  On winning, the new primary appends a no-op entry in its term and serves
  only after it commits, which also tells it the true commit index.
* **Catch-up and compaction.** A follower that is far behind (or new) gets the
  existing `/v1/replica` snapshot, then the log from there. The log is
  truncated at the snapshot, so it stays small (control-plane writes are rare:
  applies, token and volume operations).
* **Reads.** From the primary with a valid lease (checked per request, from
  step 1): linearizable in practice, bounded by the lease. Standbys still
  answer 503 to API reads.
* **Nodes.** Unchanged: heartbeats, epoch fencing, `assign/`, `reason/` and live
  node data stay asynchronous and rebuildable.

## Staging: 2a, then 2b

* **2a** moves only the data-guarding placement through `st_tx`: `volumes/`,
  the `vmove`/`vdelete` markers and the snapshot queue. The write-site guard
  test and the acknowledged-write test are scoped to those paths. Ship it
  (behind `--sync-writes`), see it run, then:
* **2b** moves the rest of the desired state (pods, configs, secrets, tokens,
  access, quotas, namespaces, `kobj/`, `cordon/`) and widens the guard.

## Cost and risk

* One round trip to the peers plus an fsync on each, per control-plane write:
  low milliseconds on a LAN. Writes are rare, so throughput is not a concern;
  latency of `colony apply` goes up by that round trip.
* **Biggest risk: missing a write site.** A handler that still writes directly
  is silently unreplicated. Mitigation: all writes go through
  `st_put`/`st_del`/`st_tx`; a test greps `server.src` and `kube.src` for
  `write_file(sdir()`/`durable_write(`/`remove(sdir()` outside that helper and
  an explicit allow-list of the "derived" paths above, so a new direct write
  fails CI.
* Replaying a log entry twice must be harmless (puts and deletes are
  idempotent: yes). A torn log tail is truncated at the last valid entry.
* Mixed versions: a peer without `/v1/append` answers 404. A server started
  with `--sync-writes` **refuses to start** if any listed peer lacks it (it
  does not warn and carry on), because it could not protect the writes it
  acknowledges. `--sync-writes` is opt-in in its first release; default on only
  after one release of use.

## Estimate

About 700-900 lines of MFL (log, append/ack, apply, catch-up, the `st_*`
wrappers and moving the roughly 40 desired-state write sites onto them), plus tests. This is a
larger change than step 1 and touches every write path, so it should ship as
its own release.

## Tests (local, three servers, as in tests/quorum.sh)

1. A write is acknowledged only after two servers have it: freeze both
   standbys; the primary's write returns 503, and nothing was applied.
2. **The acknowledged-write test**: write N pods, kill -9 the primary
   immediately after each acknowledgement; the new primary has every one
   (loop, 20 iterations). This fails on step 1 and passes on step 2.
3. A follower missing entries (frozen during writes) catches up on rejoin,
   by log or by snapshot after truncation.
4. A partitioned old primary's uncommitted entry is discarded when it rejoins
   (its log is overwritten by the new leader's).
5. A torn log tail (kill during an append) recovers on restart.
   5b. Restart recovery: kill -9 a server between commit and apply; on restart
   it replays from its last applied index and its state files match the log.
   5c. Leader change mid-replication: an old-term entry on a minority is not
   counted as committed by the new leader until its no-op commits (Raft
   5.4.2); a client that got 503 can retry the write safely.
6. The write-site guard test above.
7. Everything in tests/quorum.sh still passes.

## Decisions from review

* A log of file operations is accepted (no alternative needed).
* Built behind `--sync-writes`, in two releases (2a then 2b).
