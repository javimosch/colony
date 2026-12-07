# Changelog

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
