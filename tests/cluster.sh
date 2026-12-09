#!/bin/sh
# M1 cluster test: server + 2 nodes on localhost. Spread, node loss -> reschedule, delete.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
cleanup() { for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-test-$$" 2>/dev/null; }
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'cleanup; "$REAP" "$T"' EXIT
export COLONY_TOKEN=t-$$ COLONY_NODE_TIMEOUT_MS=2000
PORT=$("$(dirname "$0")/freeport")
fails=0
ok() { echo "ok   $1"; }
ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 60 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }

COLONY_NODE_TIMEOUT_MS=1500 COLONY_HOME=$T/s $C server --port $PORT 2>/dev/null & PIDS="$PIDS $!"
export COLONY_SERVER=http://127.0.0.1:$PORT
waitfor "curl -sf $COLONY_SERVER/healthz >/dev/null" || ko "server up"
COLONY_HOME=$T/a $C node --name a --interval 200 2>/dev/null & NA=$!; PIDS="$PIDS $NA"
COLONY_HOME=$T/b $C node --name b --interval 200 2>/dev/null & NB=$!; PIDS="$PIDS $NB"

# daemon stop must refuse a server it did not start (cli-daemon-spec §4)
COLONY_HOME=$T/s $C daemon stop --port $PORT >/dev/null 2>&1; [ $? = 110 ] && ok "daemon stop refuses an unmanaged server (110)" || ko "daemon stop refusal"
curl -sf $COLONY_SERVER/_health | grep -q '"service":"colony"' && ok "server still up, /_health open" || ko "/_health"

# auth
[ "$(COLONY_TOKEN=wrong $C get 2>/dev/null; echo $?)" = "90" ] && ok "wrong token refused" || ko "wrong token refused"
COLONY_SERVER=http://127.0.0.1:1 $C get >/dev/null 2>&1; [ $? = 100 ] && ok "unreachable exits 100" || ko "unreachable exits 100"

# both nodes must be Ready before placement, or the spread depends on start order
waitfor '[ "$($C nodes | grep -o "\"state\":\"Ready\"" | wc -l)" -eq 2 ]' || ko "both nodes Ready"
printf '{"name":"w","cmd":["sh","-c","exec sleep 300 # colony-test-%s"],"replicas":4}' $$ > $T/w.json
$C apply -f $T/w.json >/dev/null || ko apply
running() { $C get | grep -o '"state":"Running"' | wc -l; }
waitfor '[ "$(running)" -eq 4 ]' && ok "4 replicas Running" || ko "4 replicas Running ($(running))"
na=$($C get | grep -o '"node":"a"' | wc -l); nb=$($C get | grep -o '"node":"b"' | wc -l)
[ "$na" -eq 2 ] && [ "$nb" -eq 2 ] && ok "spread 2/2" || ko "spread 2/2 (a=$na b=$nb)"
$C nodes | grep -q '"state":"Ready"' && ok "nodes Ready" || ko "nodes Ready"

# node loss: stop b's agent (its jails keep running, as on a partitioned node)
kill $NB
waitfor '[ "$($C get | grep -o "\"node\":\"a\",\"state\":\"Running\"" | wc -l)" -eq 4 ]' && ok "rescheduled to a after node loss" || ko "rescheduled ($($C get))"
$C nodes | grep -q '"name":"b","state":"NotReady"' && ok "b NotReady" || ko "b NotReady"

# scale down + delete
printf '{"name":"w","cmd":["sh","-c","exec sleep 300 # colony-test-%s"],"replicas":1}' $$ > $T/w.json
$C apply -f $T/w.json >/dev/null
waitfor '[ "$(ls $T/a/run/*.pod 2>/dev/null | wc -l)" -eq 1 ]' && ok "scaled to 1" || ko "scaled to 1"
$C delete w >/dev/null
waitfor '[ -z "$(ls $T/a/run/*.pod 2>/dev/null)" ]' && ok "deleted" || ko "deleted"
for nm in "Bad" "aB" "a!b" "a/b"; do printf "{\"name\":\"%s\",\"cmd\":[\"x\"]}" "$nm" > $T/bad.json; $C apply -f $T/bad.json >/dev/null 2>&1 && ko "bad name $nm refused"; done; ok "bad names refused"

[ $fails -eq 0 ] && echo "PASS" || { echo "$fails failed"; exit 1; }
