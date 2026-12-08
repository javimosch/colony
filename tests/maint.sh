#!/bin/sh
# M10: cordon keeps new work off a node, drain moves its instances, uncordon restores it.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-mntest-$$"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
on() { $C get | grep -o "\"node\":\"$1\",\"state\":\"Running\"" | wc -l; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=m-$$ COLONY_SERVER=http://127.0.0.1:$PORT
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
# count only settled processes: an instance's launch shell carries the same
# command line for a moment before it execs, so take two equal samples
procs() { pgrep -f "colony-mntest-$$" | wc -l; }
steady() { p1=$(procs); sleep 0.5; p2=$(procs); [ "$p1" = "$p2" ] && echo $p2 || echo x; }
before=x; i=0; while [ "$before" = x ] && [ $i -lt 10 ]; do before=$(steady); i=$((i+1)); done
# what is assigned to a right now (under heavy load a node can miss heartbeats
# and lose an instance to b before the drain; drain must evict exactly the rest)
na=$(grep -lx a $T/s/server/assign/w-* 2>/dev/null | wc -l)
out=$($C drain a); echo "$out" | grep -q "\"evicted\":$na" && [ "$na" -ge 1 ] && ok "drain evicts what was on a ($na)" || ko "drain: $out (assigned to a: $na; events: $(grep -o '"reason":"Node[A-Za-z]*","object":"[ab]"' $T/s/server/events.jsonl | tr '\n' ' '))"
waitfor '[ "$(on b)" -eq 4 ] && [ "$(on a)" -eq 0 ]' && ok "drained instances run on b, none left on a" || ko "after drain a=$(on a) b=$(on b)"
# a duplicate would never go away, so the count must come back to before
after=x; i=0; while [ "$after" != "$before" ] && [ $i -lt 10 ]; do sleep 0.3; after=$(steady); i=$((i+1)); done
[ "$after" -eq "$before" ] && ok "no duplicates after drain ($after procs)" || ko "proc count $before -> $after"
$C cordon zz/x >/dev/null 2>&1; [ $? = 80 ] && ok "bad node name refused" || ko "bad name"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
