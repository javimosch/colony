#!/bin/sh
# M8: memory requests vs node capacity; Pending with a reason when nothing fits.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-rtest-$$"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$(( 24000 + $$ % 8000 )); export COLONY_TOKEN=r-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --mem-capacity 100M --interval 200 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/b $C node --name b --mem-capacity 100M --interval 200 2>/dev/null & PIDS="$PIDS $!"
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
printf '{"name":"x","cmd":["x"],"mem":"12X"}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "bad mem refused" || ko "bad mem"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
