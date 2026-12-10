#!/bin/sh
# HA quorum (docs/ha-quorum.md, step 1): three servers with --peers elect one
# primary by majority; a killed primary is replaced by exactly one standby; a
# primary frozen past its lease (SIGSTOP) refuses its first request after it
# resumes (checked at request time, not by a loop); a server that cannot reach
# the others never promotes, and the leader on the majority side keeps serving.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
rm -rf -- /tmp/colony-tests/quorum; mkdir -p /tmp/colony-tests/quorum; T=/tmp/colony-tests/quorum
PIDS=""
trap 'kill -CONT $PIDS 2>/dev/null; kill $PIDS 2>/dev/null' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { n=$2; i=0; while [ $i -lt $n ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
export COLONY_TOKEN=q-$$; unset COLONY_SERVER
PA=$("$(dirname "$0")/freeport"); PB=$((PA+1)); PC=$((PA+2)); PX=$((PA+3)); DEAD1=$((PA+8)); DEAD2=$((PA+9))
U() { echo http://127.0.0.1:$1; }
FL="--lease-ms 1200 --election-ms 1500-2500"
# start NAME PORT PEERS...  (pid in $PID_NAME)
start() { n=$1; p=$2; shift 2; ps=$(echo "$@" | tr ' ' ','); COLONY_HOME=$T/$n $C serve --port $p --advertise $(U $p) --peers $ps $FL $([ $n = A ] && echo --bootstrap) 2>$T/$n.err & eval "PID_$n=$!"; PIDS="$PIDS $!"; }
ha() { curl -s -m 1 -H "Authorization: Bearer $COLONY_TOKEN" $(U $1)/v1/ha; }
f() { ha $1 | python3 -c "import json,sys; d=json.load(sys.stdin); print($2)" 2>/dev/null; }
role() { f $1 'd["role"]'; }
term() { f $1 'd["term"]'; }
nprim() { n=0; for p in "$@"; do [ "$(role $p)" = primary ] && n=$((n+1)); done; echo $n; }
leader() { for p in "$@"; do [ "$(role $p)" = primary ] && echo $p; done; }
put() { curl -s -m 2 -o /dev/null -w '%{http_code}' -X PUT -H "Authorization: Bearer $COLONY_TOKEN" -H 'Content-Type: application/json' --data-binary '{"name":"q'$2'","cmd":["sleep","1"],"replicas":0}' $(U $1)/v1/pods; }
start A $PA $(U $PB) $(U $PC); start B $PB $(U $PA) $(U $PC); start C $PC $(U $PA) $(U $PB)
waitfor '[ "$(nprim $PA $PB $PC)" = 1 ]' 100 && sleep 1 && [ "$(nprim $PA $PB $PC)" = 1 ] && ok "three servers elect exactly one primary" || ko "election: $(role $PA) $(role $PB) $(role $PC)"
L=$(leader $PA $PB $PC); T1=$(term $L)
[ "$(put $L 1)" = 200 ] && ok "the primary takes a write" || ko "write: $(put $L 1)"
for p in $PA $PB $PC; do [ $p != $L ] && [ "$(f $p 'd["following"]')" = "$(U $L)" ] || true; done
S1=""; for p in $PA $PB $PC; do [ $p != $L ] && S1="$S1 $p"; done
[ "$(f $(echo $S1 | cut -d' ' -f1) 'd["following"]')" = "$(U $L)" ] && ok "a standby follows the primary" || ko "follow: $(ha $(echo $S1 | cut -d' ' -f1))"
# kill the primary: exactly one of the others takes over, one term higher or more
case $L in $PA) K=$PID_A ;; $PB) K=$PID_B ;; *) K=$PID_C ;; esac
kill -9 $K
waitfor '[ "$(nprim $S1)" = 1 ]' 100; SN1=$(for p in $S1; do echo "$p $(role $p) $(term $p)"; done | tr '\n' ';'); sleep 1; SN2=$(for p in $S1; do echo "$p $(role $p) $(term $p)"; done | tr '\n' ';'); L2=$(leader $S1 | head -1)
[ "$(nprim $S1)" = 1 ] && [ "$(term $L2)" -gt "$T1" ] && ok "a killed primary is replaced by exactly one standby, at a higher term" || ko "failover: T1=$T1 first=[$SN1] after1s=[$SN2] now=[$(for p in $S1; do echo "$p $(role $p) $(term $p)"; done | tr '\n' ';')]"
[ "$(put $L2 2)" = 200 ] && ok "the new primary takes writes" || ko "write2"
# the killed server returns as a standby (never as a primary of its old term)
case $L in $PA) start A $PA $(U $PB) $(U $PC); n=A ;; $PB) start B $PB $(U $PA) $(U $PC); n=B ;; *) start C $PC $(U $PA) $(U $PB); n=C ;; esac
waitfor '[ "$(f $L "d[\"following\"]")" = "$(U $L2)" ]' 60 && [ "$(role $L)" = standby ] && ok "the killed server comes back as a standby and follows the new primary" || ko "rejoin: $(ha $L)"
# freeze the new primary past its lease; another takes over; on resume its first request is refused
S2=$L
case $L2 in $PA) F=$PID_A ;; $PB) F=$PID_B ;; *) F=$PID_C ;; esac
kill -STOP $F
SURV=""; for p in $PA $PB $PC; do [ $p != $L2 ] && SURV="$SURV $p"; done
waitfor '[ "$(nprim $SURV)" = 1 ]' 100 && S2=$(leader $SURV | head -1) && ok "one of the two survivors is elected while the old primary is frozen" || ko "no election during freeze: $(for p in $SURV; do ha $p | head -c 160; echo; done)"
kill -CONT $F
code=$(put $L2 3)
[ "$code" = 503 ] && ok "the resumed old primary refuses its first write (lease checked at request time)" || ko "first write after resume: $code"
waitfor '[ "$(role $L2)" = standby ]' 50 && ok "and then steps down to standby" || ko "no step down: $(ha $L2)"
# a server cut off from the others never promotes; the majority-side leader keeps serving.
# X takes the place of the old primary L2 on a port nobody knows, with unreachable peers.
L3=$S2
case $L2 in $PA) kill $PID_A ;; $PB) kill $PID_B ;; *) kill $PID_C ;; esac
start X $PX $(U $DEAD1) $(U $DEAD2)
sleep 4.5
[ "$(role $PX)" != primary ] && ok "a server that reaches nobody never promotes (4.5 s, twice the election timeout)" || ko "isolated server promoted: $(ha $PX)"
# two candidates asking one voter for the same term at once: exactly one is granted
# (X hears no leader; 12 terms, each with two simultaneous requests)
dbl=0; tm=100
while [ $tm -lt 112 ]; do
  curl -s -m 3 -X POST -H "Authorization: Bearer $COLONY_TOKEN" "$(U $PX)/v1/vote?term=$tm&cand=c1&st=0&ss=0&lt=0&li=0" > $T/v1.out & V1=$!
  curl -s -m 3 -X POST -H "Authorization: Bearer $COLONY_TOKEN" "$(U $PX)/v1/vote?term=$tm&cand=c2&st=0&ss=0&lt=0&li=0" > $T/v2.out & V2=$!
  wait $V1 $V2
  g=$(cat $T/v1.out $T/v2.out | grep -o '"granted":true' | wc -l)
  [ "$g" -le 1 ] || dbl=$((dbl+1))
  tm=$((tm+1))
done
[ $dbl -eq 0 ] && ok "a voter never grants one term twice (12 simultaneous pairs)" || ko "double vote in $dbl of 12 terms"
code=$(put $L3 4)
[ "$code" = 200 ] && [ "$(role $L3)" = primary ] && [ "$(f $L3 'd["lease_ok"]')" = True ] && ok "the leader with a majority (itself + one standby) keeps serving" || ko "leader side: put=$code $(ha $L3 | head -c 300)"
# a lease not shorter than the minimum election timeout is warned about (colony ha shows it)
COLONY_HOME=$T/w $C serve --port $((PA+5)) --advertise $(U $((PA+5))) --peers $(U $DEAD1),$(U $DEAD2) --lease-ms 3000 --election-ms 2000-3000 2>/dev/null & PIDS="$PIDS $!"
 waitfor 'curl -s -m 1 $(U $((PA+5)))/_health >/dev/null' 30
ha $((PA+5)) | grep -q 'lease_ms (3000) >= the minimum election timeout (2000)' && ok "colony ha warns when the lease is not shorter than the minimum election timeout" || ko "warning: $(ha $((PA+5)) | head -c 300)"
# http_request has no timeout: against a frozen server colony ha must still return (bounded)
WP=$(pgrep -f "[p]ort $((PA+5)) --advertise"); kill -STOP $WP
s0=$(date +%s); out=$(COLONY_SERVER=$(U $((PA+5))) timeout 20 $C ha 2>&1); s1=$(date +%s)
kill -CONT $WP
[ $((s1-s0)) -le 8 ] && echo "$out" | grep -q unreachable && ok "colony ha against a frozen server returns in $((s1-s0)) s (bounded calls)" || ko "frozen ha: $((s1-s0)) s: $out"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
