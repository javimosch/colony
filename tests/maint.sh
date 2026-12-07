#!/bin/sh
# M10: cordon keeps new work off a node, drain moves its instances, uncordon restores it.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-mntest-$$"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
on() { $C get | grep -o "\"node\":\"$1\",\"state\":\"Running\"" | wc -l; }
PORT=$(( 26000 + $$ % 8000 )); export COLONY_TOKEN=m-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --interval 200 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/b $C node --name b --interval 200 2>/dev/null & PIDS="$PIDS $!"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 2 ]'
$C cordon b >/dev/null
$C nodes | grep -q '"name":"b"[^}]*"cordoned":true' && ok "cordon shows in nodes" || ko "cordon flag: $($C nodes)"
printf '{"name":"w","cmd":["sh","-c","exec sleep 300 # colony-mntest-%s"],"replicas":4}' $$ > $T/w.json; $C apply -f $T/w.json >/dev/null
waitfor '[ "$(on a)" -eq 4 ]' && [ "$(on b)" -eq 0 ] && ok "cordoned node gets nothing new" || ko "cordon: a=$(on a) b=$(on b)"
$C uncordon b >/dev/null; sleep 0.6
[ "$(on b)" -eq 0 ] && ok "uncordon does not move running work" || ko "uncordon moved"
before=$(pgrep -f "colony-mntest-$$" | wc -l)
out=$($C drain a); echo "$out" | grep -q '"evicted":4' && ok "drain evicts 4" || ko "drain: $out"
waitfor '[ "$(on b)" -eq 4 ] && [ "$(on a)" -eq 0 ]' && ok "drained instances run on b, none left on a" || ko "after drain a=$(on a) b=$(on b)"
sleep 2; after=$(pgrep -f "colony-mntest-$$" | wc -l)
[ "$after" -eq "$before" ] && ok "no duplicates after drain ($after procs)" || ko "proc count $before -> $after"; ps -eo pid,ppid,args | grep "[c]olony-mntest"
$C cordon zz/x >/dev/null 2>&1; [ $? = 80 ] && ok "bad node name refused" || ko "bad name"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
