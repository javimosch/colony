#!/bin/sh
# HA step 2a under stress (docs/ha-quorum-step2.md): 30 guarded writes while a
# follower is frozen, another falls behind the compacted log (and must be sent
# a snapshot), and the primary is kill -9d twice in the middle of a write.
# Every write that was ACKNOWLEDGED (HTTP 200) must exist on the new primary
# and, in the end, on every server. Also: a torn log tail plus compaction plus
# a restart recovers; two concurrent deletes of one volume: exactly one wins.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
rm -rf -- /tmp/colony-tests/synclog-chaos; mkdir -p /tmp/colony-tests/synclog-chaos; T=/tmp/colony-tests/synclog-chaos
PIDS=""; REAP=$(cd "$(dirname "$0")" && pwd)/reap
keep() { rc=$?; kill -CONT $PIDS 2>/dev/null
  if [ $rc -ne 0 ] || ls $T/*/server/check.violation >/dev/null 2>&1; then
    for n in A B C; do eval "p=\$PID_$n"; kill -0 $p 2>/dev/null && echo "$n alive" || echo "$n DEAD"; done > $T/alive 2>/dev/null
    cp -a $T /tmp/colony-tests/chaos-fail-$$; echo "evidence kept in /tmp/colony-tests/chaos-fail-$$"
  fi
  kill $PIDS 2>/dev/null; "$REAP" "$T"; }
trap keep EXIT
trap 'exit 124' TERM INT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { n=$2; i=0; while [ $i -lt $n ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
export COLONY_HA_CHECK="${COLONY_HA_CHECK-1}" COLONY_TOKEN=c-$$; unset COLONY_SERVER
PA=$("$(dirname "$0")/freeport"); PB=$((PA+1)); PC=$((PA+2))
U() { echo http://127.0.0.1:$1; }
FL="--lease-ms 700 --election-ms 900-1500 --sync-writes --log-keep 3"
start() { n=$1; p=$2; shift 2; ps=$(echo "$@" | tr ' ' ','); COLONY_HOME=$T/$n $C serve --port $p --advertise $(U $p) --peers $ps $FL $([ $n = A ] && echo --bootstrap) 2>>$T/$n.err & eval "PID_$n=$!"; PIDS="$PIDS $!"; }
ha() { curl -s -m 1 -H "Authorization: Bearer $COLONY_TOKEN" $(U $1)/v1/ha; }
f() { ha $1 | python3 -c "import json,sys; d=json.load(sys.stdin); print($2)" 2>/dev/null; }
prim() { [ "$(f $1 'd["role"]=="primary" and d["lease_ok"]')" = True ]; }
nprim() { n=0; for p in "$@"; do prim $p && n=$((n+1)); done; echo $n; }
leader() { for p in "$@"; do prim $p && echo $p; done; }
dir_of() { case $1 in $PA) echo $T/A/server ;; $PB) echo $T/B/server ;; *) echo $T/C/server ;; esac; }
pid_of() { case $1 in $PA) echo $PID_A ;; $PB) echo $PID_B ;; *) echo $PID_C ;; esac; }
name_of() { case $1 in $PA) echo A ;; $PB) echo B ;; *) echo C ;; esac; }
others() { for p in $PA $PB $PC; do [ $p != $1 ] && echo $p; done; }
peers_of() { others $1 | while read q; do U $q; done | tr '\n' ' '; }
# a snapshot order is a guarded write (vsnap/take.vN@sN) that needs only a bound volume: seed 30 + one to delete
for n in A; do mkdir -p $T/$n/server/volumes; i=0; while [ $i -lt 30 ]; do echo n1 > $T/$n/server/volumes/v$i; i=$((i+1)); done; echo n1 > $T/$n/server/volumes/dx; done
# post P I OUTFILE: the write; the HTTP code goes to OUTFILE
post() { curl -s -m 4 -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $COLONY_TOKEN" "$(U $1)/v1/volumes/v$2/snapshot?name=s$2" > $3 2>/dev/null; }
start A $PA $(U $PB) $(U $PC); start B $PB $(U $PA) $(U $PC); start C $PC $(U $PA) $(U $PB)
waitfor '[ "$(nprim $PA $PB $PC)" = 1 ]' 100; L=$(leader $PA $PB $PC)
waitfor '[ "$(f $L "d[\"log\"][\"ready\"]")" = True ]' 50
: > $T/acked; FROZEN=""; kills=0
wi=0
while [ $wi -lt 30 ]; do
  # a random follower is frozen for writes 3..8, long enough to fall behind the compacted log
  if [ $wi -eq 3 ]; then
    FS=$(others $L); ns=$(date +%N | sed 's/^0*//'); FZ=$(echo $FS | cut -d' ' -f$(( ${ns:-0} / 1000 % 2 + 1 )))
    kill -STOP $(pid_of $FZ); FROZEN=$FZ
  fi
  if [ $wi -eq 9 ]; then
    kill -CONT $(pid_of $FROZEN); FROZEN=""
    # it is sent the snapshot; wait for it before the next fault
    waitfor '[ "$(f $FZ "d[\"log\"][\"last\"]")" = "$(f $L "d[\"log\"][\"last\"]")" ]' 100
  fi
  if [ $wi -eq 12 ] || [ $wi -eq 22 ]; then
    # kill -9 the primary in the middle of the write (0-30 ms in)
    post $L $wi $T/code.$wi & WP=$!
    ns=$(date +%N | sed 's/^0*//'); sleep 0.0$(( ${ns:-0} / 1000000 % 4 ))
    kill -9 $(pid_of $L); wait $WP 2>/dev/null; wait $(pid_of $L) 2>/dev/null
    [ "$(cat $T/code.$wi 2>/dev/null)" = 200 ] && echo $wi >> $T/acked
    kills=$((kills+1)); DEAD=$L
    waitfor '[ "$(nprim $(others $DEAD))" = 1 ]' 120
    L=$(leader $(others $DEAD))
    nm=$(name_of $DEAD); start $nm $DEAD $(peers_of $DEAD)
    wi=$((wi+1)); continue
  fi
  # a client tries the servers in turn until one acknowledges
  # (a client retries through an election gap: three passes over the servers)
  for round in 1 2 3; do
    for p in $L $PA $PB $PC; do post $p $wi $T/code.$wi; [ "$(cat $T/code.$wi)" = 200 ] && break; done
    [ "$(cat $T/code.$wi)" = 200 ] && { echo $wi >> $T/acked; break; }
    sleep 0.4; L=$(leader $PA $PB $PC); L=${L:-$PA}
  done
  wi=$((wi+1))
done
[ -n "$FROZEN" ] && kill -CONT $(pid_of $FROZEN)
na=$(wc -l < $T/acked)
waitfor '[ "$(nprim $PA $PB $PC)" = 1 ]' 150; NL=$(leader $PA $PB $PC)
waitfor '[ "$(f $NL "d[\"log\"][\"ready\"]")" = True ]' 100
lost=""; for w in $(cat $T/acked); do [ -e $(dir_of $NL)/vsnap/take.v$w@s$w ] || lost="$lost $w"; done
[ -z "$lost" ] && [ $na -ge 25 ] && ok "all $na acknowledged writes (2 kill -9 mid-write, a frozen follower) are on the primary" || ko "acked=$na lost:$lost"
same() { a=$(ls $(dir_of $1)/vsnap | sort | tr '\n' ' '); b=$(ls $(dir_of $2)/vsnap | sort | tr '\n' ' '); [ "$a" = "$b" ]; }
waitfor 'same $PA $PB && same $PB $PC' 150 && ok "after the chaos every server holds the same state (the frozen one was sent a snapshot)" || ko "states differ: $(for p in $PA $PB $PC; do echo "$(name_of $p):$(ls $(dir_of $p)/vsnap | wc -l)"; done | tr '\n' ' ')"
b=$(cat $(dir_of $NL)/log_base 2>/dev/null); [ "${b:-0}" -gt 0 ] && ok "the log was compacted (base $b, keep 3)" || ko "no compaction: base=$b"
# torn tail + compaction + restart
S=$(others $NL | head -1); kill -9 $(pid_of $S); wait $(pid_of $S) 2>/dev/null
echo '{"t":9,"i":9999,"ops":[{"k":"put"' > $(dir_of $S)/log/0000009999; echo x > $(dir_of $S)/log/0000000050.tmp-abc
nm=$(name_of $S); start $nm $S $(peers_of $S)
waitfor '[ "$(f '$S' "d[\"role\"]")" = standby ]' 100
waitfor '[ "$(f '$S' "d[\"log\"][\"last\"]")" = "$(f '$NL' "d[\"log\"][\"last\"]")" ] && same '$S' '$NL 150 && ok "a torn log tail is dropped at start; the server converges to the primary (compacted log)" || ko "torn: $(f $S 'd["log"]') vs $(f $NL 'd["log"]')"
[ ! -e $(dir_of $S)/log/0000009999 ] && ok "the torn entry is gone" || ko "torn entry kept"
# two concurrent deletes of one volume: exactly one wins
NL=$(leader $PA $PB $PC)
d1=$T/del1; d2=$T/del2
curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $COLONY_TOKEN" $(U $NL)/v1/volumes/dx/delete > $d1 & W1=$!
curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $COLONY_TOKEN" $(U $NL)/v1/volumes/dx/delete > $d2 & W2=$!
wait $W1 $W2
n200=0; for x in $d1 $d2; do [ "$(cat $x)" = 200 ] && n200=$((n200+1)); done
[ $n200 -eq 1 ] && ok "two concurrent deletes of one volume: exactly one wins ($(cat $d1) $(cat $d2))" || ko "deletes: $(cat $d1) $(cat $d2)"
for n in A B C; do [ -e $T/$n/server/check.violation ] && ko "invariant on $n: $(cat $T/$n/server/check.violation)"; grep -h "bind_failed" $T/$n.err | head -1; done
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
