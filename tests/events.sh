#!/bin/sh
# M13: the server records apply, scheduling, readiness, restarts, node loss and maintenance.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-etest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=e-$$ COLONY_SERVER=http://127.0.0.1:$PORT COLONY_NODE_TIMEOUT_MS=1500
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --interval 200 2>/dev/null & NA=$!; PIDS="$PIDS $NA"
waitfor '$C events | grep -q "\"reason\":\"NodeReady\",\"object\":\"a\""' && ok "NodeReady" || ko "NodeReady: $($C events)"
printf '{"name":"cr","cmd":["sh","-c","sleep 0.3; exit 1 # colony-etest-%s"]}' $$ > $T/p.json; $C apply -f $T/p.json >/dev/null
waitfor '$C events | grep -q "\"reason\":\"Applied\",\"object\":\"cr\""' && ok "Applied" || ko "Applied"
waitfor '$C events | grep -q "\"reason\":\"Scheduled\",\"object\":\"cr-0\",\"message\":\"placed on a\""' && ok "Scheduled" || ko "Scheduled"
waitfor '$C events | grep -q "\"reason\":\"Restarted\",\"object\":\"cr-0\""' && ok "Restarted" || ko "Restarted: $($C events)"
$C events cr | grep -q '"object":"a"' && ko "prefix filter leaks" || ok "events PREFIX filters"
$C drain a >/dev/null
$C events a | grep -q '"reason":"NodeDrained"' && ok "drain recorded" || ko "drain event"
waitfor '$C events | grep -q "\"reason\":\"Unschedulable\",\"object\":\"cr-0\""' && ok "Unschedulable with reason" || ko "Unschedulable"
kill $NA
waitfor '$C events | grep -q "\"reason\":\"NodeLost\",\"object\":\"a\""' && ok "NodeLost" || ko "NodeLost"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
