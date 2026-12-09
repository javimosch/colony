#!/bin/sh
# M2: liveness probe restarts an unhealthy instance; spec change rolls one at a time.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "colony-mtest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
restarts() { $C get | grep -o "\"name\":\"$1\"[^}]*" | grep -o '"restarts":[0-9]*' | cut -d: -f2; }

touch $T/healthy
printf '{"name":"p","cmd":["sh","-c","exec sleep 300 # colony-mtest-%s"],"probe":["test","-f","%s/healthy"],"probe_every_ms":100,"probe_fails":2}' $$ $T > $T/p.json
$C apply -f $T/p.json >/dev/null
$C agent --interval 50 2>/dev/null & AG=$!
sleep 1
[ "$(restarts p-0)" = "0" ] && ok "healthy probe: no restart" || ko "healthy probe ($(restarts p-0))"
rm $T/healthy; sleep 1.2; touch $T/healthy; sleep 0.5
[ "$(restarts p-0)" -ge 1 ] && ok "failing probe restarts ($(restarts p-0))" || ko "failing probe restarts"
$C delete p >/dev/null

printf '{"name":"r","cmd":["sh","-c","exec sleep 300 # colony-mtest-%s v1"],"replicas":3}' $$ > $T/r.json
$C apply -f $T/r.json >/dev/null; sleep 1
$C rollout r | grep -q '"complete":true' && ok "v1 rollout complete" || ko "v1 rollout: $($C rollout r)"
printf '{"name":"r","cmd":["sh","-c","exec sleep 300 # colony-mtest-%s v2"],"replicas":3}' $$ > $T/r.json
$C apply -f $T/r.json >/dev/null
min=3; i=0
while [ $i -lt 40 ]; do
  n=$($C rollout r | grep -o '"running":[0-9]*' | cut -d: -f2); [ "$n" -lt $min ] && min=$n
  $C rollout r | grep -q '"complete":true' && break; sleep 0.05; i=$((i+1))
done
$C rollout r | grep -q '"updated":3,"complete":true' && ok "v2 rolled out" || ko "v2 rollout: $($C rollout r)"
[ $min -ge 2 ] && ok "never below 2/3 running during rollout (min $min)" || ko "availability during rollout (min $min)"
sleep 1.5; [ "$(pgrep -fc "colony-mtest-$$ v1")" = "0" ] && ok "no v1 left" || ko "v1 leftovers"

[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
