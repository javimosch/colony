#!/bin/sh
# M9: node labels, node_selector, max_per_node, replicas spread across nodes.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-ptest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
on() { $C get | grep -o "\"pod\":\"$1\",\"node\":\"$2\",\"state\":\"Running\"" | wc -l; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=p-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --label zone=eu --label disk=ssd --interval 200 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/b $C node --name b --label zone=eu --interval 200 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/c $C node --name c --label zone=us --interval 200 2>/dev/null & PIDS="$PIDS $!"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 3 ]'
$C nodes | grep -q '"labels":\["zone=eu","disk=ssd"\]' && ok "nodes report labels" || ko "labels: $($C nodes)"
pod() { printf '{"name":"%s","cmd":["sh","-c","exec sleep 300 # colony-ptest-%s"],"replicas":%s%s}' $1 $$ $2 "$3" > $T/$1.json; $C apply -f $T/$1.json >/dev/null; }
pod eu 4 ',"node_selector":["zone=eu"]'
pod sp 3 ''
pod one 4 ',"max_per_node":1'
pod none 1 ',"node_selector":["zone=us","disk=ssd"]'
waitfor '[ "$(on eu a)" -eq 2 ] && [ "$(on eu b)" -eq 2 ]' && ok "selector zone=eu: 2 on a, 2 on b, none on c" || ko "selector: a=$(on eu a) b=$(on eu b) c=$(on eu c)"
[ "$(on eu c)" -eq 0 ] || ko "eu instance on c"
waitfor '[ "$(on sp a)" -eq 1 ] && [ "$(on sp b)" -eq 1 ] && [ "$(on sp c)" -eq 1 ]' && ok "3 replicas spread one per node" || ko "spread: $(on sp a)/$(on sp b)/$(on sp c)"
waitfor '[ "$($C get | grep -o "\"pod\":\"one\",\"node\":\"[abc]\",\"state\":\"Running\"" | wc -l)" -eq 3 ]' && ok "max_per_node=1: 3 of 4 run on 3 nodes" || ko "max_per_node: $($C get | grep -o '"pod":"one"[^}]*')"
$C get | grep -q '"pod":"one"[^}]*"state":"Pending"[^}]*"reason":"every matching node already runs max_per_node=1' && ok "4th Pending with reason" || ko "max_per_node reason"
$C get | grep -q '"pod":"none"[^}]*"reason":"no Ready node matches node_selector zone=us,disk=ssd"' && ok "unmatched selector reason" || ko "unmatched: $($C get | grep -o '"pod":"none"[^}]*')"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
