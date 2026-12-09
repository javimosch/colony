# HA quorum: design (for review, nothing built yet)

## Today

One primary, N standbys. A standby pulls `/v1/replica` every 500 ms and
promotes itself when the primary has been unreachable for
`--promote-after-ms`, or by hand (`colony promote`). Each promotion bumps an
**epoch**; nodes remember the highest epoch they have seen and a primary that
hears of a newer one fences itself (`Fenced`).

What this does not give, compared with k3s on embedded etcd:

1. **Split brain on a partition.** Standby A cannot reach the primary, so it
   promotes (epoch 2) while the primary is alive and serving the nodes on its
   side. Two primaries write for as long as the partition lasts; the state
   forks. Fencing only helps once a node has seen both epochs.
2. **Two standbys can promote at once** (both epoch 2) after a primary loss.
3. Acknowledged writes in the last ~500 ms can be lost on a failover
   (asynchronous copy). This one is a durability limit, not a safety one.

## Proposal, in two steps

### Step 1: election by majority, leases, no split brain (this document)

Servers know each other: `--peers URL,URL,URL` (all voters, itself included;
an odd count, 3 or 5). `--follow`/`--promote-after-ms` keep working for the
two-server setup, documented as "no quorum".

* **Term** = the existing epoch. Each server persists `term` and `voted_for`
  (term-scoped) in its state dir, with fsync before answering a vote.
* **Election.** A standby that has not heard the leader for a randomised
  3-5 s (jittered, so two standbys rarely collide) becomes a candidate: it
  writes `term+1`, votes for itself, and asks every peer `POST /v1/vote
  {term, candidate, synced_at}`. A voter grants if `term` is higher than any
  it has voted in **and** the candidate's last applied snapshot is at least as
  fresh as its own (`synced_at`, the leader's own clock stamped into each
  snapshot, so freshness never compares two machines' clocks). A majority of
  grants makes the candidate primary for that term. No majority: back off and
  retry. A server never promotes without a majority, so a minority side of a
  partition cannot elect.
* **Lease.** The primary needs to hear from a majority (its own heartbeats to
  peers, acknowledged) at least every `lease` (default 2 s, measured on its own
  monotonic clock). Without a quorum acknowledgement it **steps down**: it stops
  answering writes with 503 and goes back to standby. A deposed primary on the
  minority side therefore stops by itself, even though no one told it. The
  lease (2 s) is shorter than the smallest election timeout (3 s), so the old
  leader stops before a new one can be elected.
* **Nodes** keep sending `epoch` on heartbeats (unchanged fencing); they also
  accept only a primary whose term is not older than the highest they have
  seen, as today.
* **Reads** on a standby stay refused (`503 standby`), as today; the client
  library already walks the server list.

Guarantee after step 1: at most one primary per term and **no two primaries
serving writes at the same time** (bounded by the lease), under partitions and
crashes. Not guaranteed: durability of the last ~500 ms of acknowledged writes
(asynchronous copy), so a failover can lose them. This is stated in the docs.

### Step 2 (later, separate decision): majority-acknowledged writes

The primary answers a mutating request only after a majority has the change
(replicate the affected files, or a small append-only log of operations, then
ack). That closes the durability gap but touches every write path (apply,
kube API, tokens, volume ops, events), so it is a separate project and not
needed for "no split brain".

## Changes in the code

| Where | What |
|---|---|
| `server.src` | `ha_term`/`ha_voted` helpers; `POST /v1/vote`; election loop beside `follow_loop`; lease check in the primary loop that flips `role` to standby and rejects writes |
| `main.src` | `--peers`, `--lease-ms`, `--election-ms`; `colony ha` shows term, role, peers, who voted for whom, lease age |
| `core.src` | no change to pods; nodes keep the epoch rule |
| docs | `k3s-compat.md` Ops row ("majority election, leases; writes in the last 500 ms may be lost"), README HA section |

Estimate: about 400-600 lines of MFL plus tests; no new dependency.

## Tests (all on one machine, three servers on different ports)

1. Three servers elect one primary; the other two follow.
2. Kill the primary: exactly one standby wins (repeat 20 times with jitter), a
   node moves to it, the epoch is higher by one.
3. Partition (SIGSTOP the primary): a standby is elected; resume the old
   primary: it is fenced and steps down, its writes during the pause are not
   in the new state (documented loss, asserted).
4. Isolate one standby (it cannot reach the others): it does **not** promote
   itself, however long it waits (the case the current code gets wrong).
5. Two standbys race: at most one primary per term (term uniqueness checked
   from the persisted `voted_for` files).
6. Two-server `--follow` mode still behaves as today.

Partitions are simulated by pausing processes and by a peer list that omits
the other side, not by firewall rules, so the tests stay local and under the
30 s limit.

## Open questions for the reviewer

* Is step 1 alone acceptable as "HA quorum" in the compatibility table, with
  the durability gap named, or should the row stay lower until step 2?
* Peer discovery: static `--peers` only (proposed), or also joining by token?
* Default lease and election timeouts (2 s lease / 3-5 s jittered election) for LAN use;
  slower WAN links would raise both.
