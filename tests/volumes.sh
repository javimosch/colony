#!/bin/sh
# Volumes: a named volume binds to the node it is first placed on; when that node
# dies the pod waits for it (never starts empty elsewhere), and the data is
# there when the node comes back. release drops the binding.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-voltest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=v-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_NODE_TIMEOUT_MS=1500 COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --interval 200 2>/dev/null & NA=$!; PIDS="$PIDS $NA"
COLONY_HOME=$T/b $C node --name b --interval 200 2>/dev/null & NB=$!; PIDS="$PIDS $NB"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 2 ]'
printf '{"name":"db","cmd":["sh","-c","echo up >> /data/log; exec sleep 300 # colony-voltest-%s"],"volumes":["dbdata:/data"]}' $$ > $T/db.json
$C apply -f $T/db.json >/dev/null || ko "apply"
waitfor '$C get | grep -q "\"state\":\"Running\""' && ok "volume pod Running" || ko "run: $($C get)"
N=$($C get | sed -n 's/.*"node":"\([ab]\)".*/\1/p'); O=a; [ "$N" = a ] && O=b
$C volumes | grep -q "\"name\":\"dbdata\",\"node\":\"$N\"" && ok "volume bound to node $N" || ko "volumes: $($C volumes)"
[ "$(wc -l < $T/$N/volumes/dbdata/log)" -eq 1 ] && ok "data written in the node's volume dir" || ko "no data on $N"
# node N dies with its jail
NP=$NA; [ "$N" = b ] && NP=$NB; kill $NP; sleep 0.2; pkill -f "colony-voltest-$$"
waitfor '$C get | grep -q "waiting for node $N"' && ok "pod waits for its volume's node" || ko "reason: $($C get)"
sleep 1; $C get | grep -q "\"node\":\"$O\"" && ko "moved to $O and started empty" || ok "not moved to the other node"
COLONY_HOME=$T/$N $C node --name $N --interval 200 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C get | grep -q "\"node\":\"$N\",\"state\":\"Running\""' && ok "back on $N when it returns" || ko "return: $($C get)"
waitfor '[ "$(wc -l < $T/$N/volumes/dbdata/log)" -eq 2 ]' && ok "same data after the move back (2 lines)" || ko "log lines: $(wc -l < $T/$N/volumes/dbdata/log)"
printf '{"name":"reader","cmd":["sh","-c","exec sleep 300 # colony-voltest-%s"],"volumes":["dbdata:/src:ro"],"replicas":2}' $$ > $T/r.json; $C apply -f $T/r.json >/dev/null
waitfor '[ "$($C get | grep -o "\"pod\":\"reader\",\"node\":\"$N\",\"state\":\"Running\"" | wc -l)" -eq 2 ]' && ok "a second pod sharing the volume runs on the same node ($N), both replicas" || ko "reader placement: $($C get | grep -o '"pod":"reader","node":"[a-z]*"')"
$C delete reader >/dev/null
$C events dbdata | grep -q VolumeBound && ok "VolumeBound event" || ko "events"
$C volume release dbdata | grep -q '"released":"dbdata"' && ! $C volumes | grep -q dbdata && ok "release drops the binding" || ko "release: $($C volumes)"
printf '{"name":"x","cmd":["true"],"volumes":["v:/var/lib/v"]}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "nested volume target refused (85)" || ko "nested target accepted"
printf '{"name":"x","cmd":["true"],"volumes":["../v:/v"]}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "bad volume name refused (85)" || ko "bad name accepted"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
