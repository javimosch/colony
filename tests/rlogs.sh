#!/bin/sh
# M14: colony logs INSTANCE works from anywhere: server -> node agent API.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-lgtest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); AP=$((PORT+1)); export COLONY_TOKEN=l-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --api-port $AP --interval 200 2>/dev/null & PIDS="$PIDS $!"
printf '{"name":"lg","cmd":["sh","-c","for i in 1 2 3 4 5; do echo line-$i; done; exec sleep 300 # colony-lgtest-%s"]}' $$ > $T/p.json; $C apply -f $T/p.json >/dev/null
waitfor '$C logs lg-0 2>/dev/null | grep -q line-5' && ok "remote logs through the server" || ko "remote logs: $($C logs lg-0 2>&1)"
[ "$($C logs lg-0 --tail 2 | wc -l)" -eq 2 ] && ok "--tail 2" || ko "tail: $($C logs lg-0 --tail 2)"
$C logs nope-0 >/dev/null 2>&1; [ $? = 92 ] && ok "unknown instance -> 92" || ko "unknown instance"
curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$AP/v1/logs/lg-0 | grep -q 401 && ok "node API needs the token" || ko "node API auth"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
