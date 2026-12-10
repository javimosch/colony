#!/bin/sh
# HA quorum step 2a (docs/ha-quorum-step2.md): with --sync-writes the state
# that guards data (volume bindings, move/delete/snapshot markers) is written
# through a log and acknowledged only once a majority has it.
#  - no majority: the binding is not made (nothing applied, nothing lost);
#  - the acknowledged-write test: a volume bound on the leader survives the
#    leader being kill -9'd right after, on the new leader;
#  - a restarted server replays its log and ends with the leader's state;
#  - a peer without /v1/append makes --sync-writes refuse to start;
#  - no guarded write bypasses the log (grep guard).
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
SRC=$(cd "$(dirname "$0")/.." && pwd)/src
rm -rf -- /tmp/colony-tests/synclog; mkdir -p /tmp/colony-tests/synclog; T=/tmp/colony-tests/synclog
PIDS=""; REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill -CONT $PIDS 2>/dev/null; kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { n=$2; i=0; while [ $i -lt $n ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
export COLONY_TOKEN=s-$$; unset COLONY_SERVER
PA=$("$(dirname "$0")/freeport"); PB=$((PA+1)); PC=$((PA+2)); PF=$((PA+6))
U() { echo http://127.0.0.1:$1; }
FL="--lease-ms 1200 --election-ms 1500-2500 --sync-writes"
start() { n=$1; p=$2; shift 2; ps=$(echo "$@" | tr ' ' ','); COLONY_HOME=$T/$n $C serve --port $p --advertise $(U $p) --peers $ps $FL $([ $n = A ] && echo --bootstrap) 2>$T/$n.err & eval "PID_$n=$!"; PIDS="$PIDS $!"; }
ha() { curl -s -m 1 -H "Authorization: Bearer $COLONY_TOKEN" $(U $1)/v1/ha; }
f() { ha $1 | python3 -c "import json,sys; d=json.load(sys.stdin); print($2)" 2>/dev/null; }
role() { f $1 'd["role"]'; }
# a primary counts only while it holds its lease (a stale one lingers until it hears the new term)
prim() { [ "$(f $1 'd["role"]=="primary" and d["lease_ok"]')" = True ]; }
nprim() { n=0; for p in "$@"; do prim $p && n=$((n+1)); done; echo $n; }
leader() { for p in "$@"; do prim $p && echo $p; done; }
dir_of() { case $1 in $PA) echo $T/A/server ;; $PB) echo $T/B/server ;; *) echo $T/C/server ;; esac; }
pid_of() { case $1 in $PA) echo $PID_A ;; $PB) echo $PID_B ;; *) echo $PID_C ;; esac; }
name_of() { case $1 in $PA) echo A ;; $PB) echo B ;; *) echo C ;; esac; }
others() { for p in $PA $PB $PC; do [ $p != $1 ] && echo $p; done; }
SRV="$(U $PA),$(U $PB),$(U $PC)"
pod() { printf '{"name":"%s","volumes":["%s:/d"],"cmd":["sleep","300"]}' $1 $2 > $T/$1.json; COLONY_SERVER=$(U $L) $C apply -f $T/$1.json >/dev/null 2>&1; }
# a guard: the log is the only writer of the guarded state
bad=$(grep -n 'sdir() *+ *"/\(volumes\|vmove\|vdelete\|vsnap\)' $SRC/*.src | grep -v 'read_file\|list_dir\|file_size\|trim(read\|^'$SRC'/guide_gen' | grep -v 'mkdir(')
[ -z "$bad" ] && ok "no guarded path is written outside the log (st_tx)" || ko "direct writes: $bad"
start A $PA $(U $PB) $(U $PC); start B $PB $(U $PA) $(U $PC); start C $PC $(U $PA) $(U $PB)
waitfor '[ "$(nprim $PA $PB $PC)" = 1 ]' 100; sleep 1
L=$(leader $PA $PB $PC)
waitfor '[ "$(f $L "d[\"log\"][\"ready\"]")" = True ]' 50 && ok "the elected leader commits its no-op before serving" || ko "not ready: $(ha $L)"
COLONY_HOME=$T/n1 COLONY_SERVER=$SRV $C node --name n1 --interval 100 --api-port 0 2>$T/n1.err & PIDS="$PIDS $!"
waitfor 'COLONY_SERVER=$(U $L) $C nodes | grep -q Ready' 100 || ko "node did not join: $(cat $T/n1.err | head -3)"
# 1. no majority: both standbys frozen, the volume cannot be bound
for p in $(others $L); do kill -STOP $(pid_of $p); done
pod p1 v1
waitfor '[ "$(f $L "d[\"log\"][\"last\"]")" -gt "$(f $L "d[\"log\"][\"commit\"]")" ]' 25 && sleep 1
[ ! -e $(dir_of $L)/volumes/v1 ] && [ "$(f $L 'd["log"]["last"]')" -gt "$(f $L 'd["log"]["commit"]')" ] && ok "no majority: the entry is logged but not committed, so the volume is not bound" || ko "no-majority state: $(f $L 'd["log"]') bound=$(ls $(dir_of $L)/volumes 2>/dev/null)"
for p in $(others $L); do kill -CONT $(pid_of $p); done
# either the old leader keeps its lease or a standby takes over: the binding must commit on whoever leads
# (re-resolve the leader and re-apply each round: leadership may still be changing)
waitfor 'L=$(leader $PA $PB $PC); [ -n "$L" ] && { [ -e $(dir_of $L)/volumes/v1 ] || { pod p1 v1; false; }; }' 250 && ok "majority back: the binding commits" || ko "no binding after the majority returned: leader='$L' $(f ${L:-$PA} 'd["log"]')"
cnt=0; for p in $PA $PB $PC; do waitfor '[ -e $(dir_of $p)/volumes/v1 ]' 50 && cnt=$((cnt+1)); done
[ $cnt -eq 3 ] && ok "the binding reached every server's state through the log" || ko "binding on $cnt of 3"
# 2. acknowledged-write test: bind, then kill -9 the leader at once
k=2
while [ $k -le 3 ]; do
  L=$(leader $PA $PB $PC); pod p$k v$k
  # (apply again while waiting: the apply may have met a leader that was changing)
  waitfor '[ -e $(dir_of $L)/volumes/v'$k' ] || { pod p'$k' v'$k'; false; }' 100 || ko "v$k never bound"
  kill -9 $(pid_of $L); wait $(pid_of $L) 2>/dev/null
  waitfor '[ "$(nprim $(others $L))" = 1 ]' 120
  NL=$(leader $(others $L))
  waitfor '[ "$(f $NL "d[\"log\"][\"ready\"]")" = True ]' 100
  [ -n "$NL" ] && [ -e $(dir_of $NL)/volumes/v$k ] && ok "v$k, acknowledged just before kill -9, is on the new leader" || ko "v$k lost: dead leader $L, new leader '$NL' $(f $NL 'd["log"]'); survivors: $(for q in $(others $L); do echo "$q:$(f $q 'd["log"]') files=$(ls $(dir_of $q)/log | tr '\n' ' ') vols=$(ls $(dir_of $q)/volumes | tr '\n' ' ')"; done); dead log: $(ls $(dir_of $L)/log | tr '\n' ' ') $(for e in $(ls $(dir_of $L)/log | tail -3); do cat $(dir_of $L)/log/$e; echo; done)"
  nm=$(name_of $L); start $nm $L $(others $L | while read q; do U $q; done | tr '\n' ' ')
  waitfor '[ "$(role '$L')" = standby ]' 100
  k=$((k+1))
done
# 3. restart recovery: kill -9 a standby, restart, its log replays to the leader's state
L=$(leader $PA $PB $PC); S=$(others $L | head -1)
kill -9 $(pid_of $S); wait $(pid_of $S) 2>/dev/null
nm=$(name_of $S); start $nm $S $(others $S | while read q; do U $q; done | tr '\n' ' ')
waitfor '[ "$(role '$S')" = standby ]' 100
waitfor '[ "$(f '$S' "d[\"log\"][\"applied\"]")" = "$(f '$L' "d[\"log\"][\"commit\"]")" ] && [ "$(f '$S' "d[\"log\"][\"applied\"]")" -gt 0 ]' 100 && ok "a restarted server replays its log up to the leader's commit" || ko "replay: standby $(f $S 'd["log"]') vs leader $(f $L 'd["log"]')"
[ "$(ls $(dir_of $S)/volumes | sort | tr '\n' ' ')" = "$(ls $(dir_of $L)/volumes | sort | tr '\n' ' ')" ] && ok "and its volume state equals the leader's" || ko "state differs: $(ls $(dir_of $S)/volumes) vs $(ls $(dir_of $L)/volumes)"
# 4. an old peer without /v1/append: --sync-writes refuses to start
python3 - $PF <<'PY' &
import http.server,sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s): s.send_response(404); s.end_headers()
    do_POST=do_GET
    def log_message(*a): pass
http.server.HTTPServer(("127.0.0.1",int(sys.argv[1])),H).serve_forever()
PY
PIDS="$PIDS $!"; sleep 0.5
out=$(COLONY_HOME=$T/old timeout 10 $C serve --port $((PF+1)) --advertise $(U $((PF+1))) --peers $(U $PF),$(U $((PF+2))) --sync-writes 2>&1); rc=$?
[ $rc = 80 ] && echo "$out" | grep -q "does not know /v1/append" && ok "--sync-writes refuses to start when a peer lacks /v1/append" || ko "old peer: rc=$rc $out"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
