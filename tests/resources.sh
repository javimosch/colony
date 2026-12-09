#!/bin/sh
# M8: memory and cpu requests vs node capacity; Pending with a reason when nothing fits.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-rtest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=r-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --mem-capacity 100M --cpu-capacity 1 --interval 200 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/b $C node --name b --mem-capacity 100M --cpu-capacity 1 --interval 200 2>/dev/null & PIDS="$PIDS $!"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 2 ]'
$C nodes | grep -q '"mem_capacity":104857600' && ok "nodes report capacity" || ko "capacity: $($C nodes)"
printf '{"name":"w","cmd":["sh","-c","exec sleep 300 # colony-rtest-%s"],"replicas":4,"mem":"40M"}' $$ > $T/w.json
printf '{"name":"big","cmd":["sh","-c","exec sleep 300 # colony-rtest-%s"],"mem":"60M"}' $$ > $T/big.json
$C apply -f $T/w.json >/dev/null
waitfor '[ "$($C get | grep -o "\"state\":\"Running\"" | wc -l)" -eq 4 ]' && ok "4 x 40M placed on 2 x 100M" || ko "placement: $($C get)"
$C apply -f $T/big.json >/dev/null; sleep 1
$C get | grep -q '"name":"big-0"[^}]*"state":"Pending"[^}]*"reason":"no node has 60M of memory free"' && ok "60M Pending with reason" || ko "no-fit reason: $($C get | grep -o '"name":"big-0"[^}]*')"
printf '{"name":"w","cmd":["sh","-c","exec sleep 300 # colony-rtest-%s"],"replicas":2,"mem":"40M"}' $$ > $T/w.json
$C apply -f $T/w.json >/dev/null
waitfor '$C get | grep -q "\"name\":\"big-0\"[^}]*\"state\":\"Running\""' && ok "fits after scale-down" || ko "after scale-down: $($C get)"
$C nodes | grep -q '"cpu_capacity":1000' && ok "nodes report cpu capacity" || ko "cpu capacity: $($C nodes)"
printf '{"name":"cp","cmd":["sh","-c","exec sleep 300 # colony-rtest-%s"],"replicas":3,"cpu":"600m"}' $$ > $T/cp.json
$C apply -f $T/cp.json >/dev/null
waitfor '[ "$($C get | grep -o "\"name\":\"cp-[0-9]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 2 ]' && ok "2 x 600m cpu placed on 2 x 1 core" || ko "cpu placement: $($C get)"
waitfor '$C get | grep -q "\"name\":\"cp-[0-9]\"[^}]*\"state\":\"Pending\"[^}]*\"reason\":\"no node has 600m cpu free\""' && ok "third 600m Pending with a cpu reason" || ko "cpu reason: $($C get | grep -o '"name":"cp-[^}]*')"
for bad in '"cpu":"abc"' '"cpu":"1.2.3"' '"cpu":"0"' '"cpu":"5mm"'; do printf '{"name":"x","cmd":["x"],%s}' "$bad" > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] || ko "accepted $bad"; done; ok "bad cpu values refused"
printf '{"name":"x","cmd":["x"],"mem":"12X"}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "bad mem refused" || ko "bad mem"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
