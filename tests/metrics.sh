#!/bin/sh
# M15: Prometheus /metrics behind the token.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-mxtest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=x-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --api-port 0 --interval 200 2>/dev/null & PIDS="$PIDS $!"
printf '{"name":"m","cmd":["sh","-c","exec sleep 300 # colony-mxtest-%s"],"replicas":2}' $$ > $T/p.json; $C apply -f $T/p.json >/dev/null
M() { curl -s -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER/metrics; }
waitfor 'M | grep -q "colony_instances_ready{pod=\"m\"} 2"' && ok "instances_ready" || ko "metrics: $(M)"
M | grep -q 'colony_instances{pod="m",state="Running"} 2' && ok "instances by state" || ko "instances"
M | grep -q 'colony_nodes{state="ready"} 1' && ok "nodes" || ko "nodes"
M | grep -q '^# TYPE colony_restarts_total counter' && ok "TYPE lines" || ko "TYPE"
[ "$(curl -s -o /dev/null -w '%{http_code}' $COLONY_SERVER/metrics)" = 401 ] && ok "token required" || ko "open metrics"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
