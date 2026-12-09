#!/bin/sh
# High availability: a standby (serve --follow) copies the primary's state and
# refuses requests (503); nodes and the CLI take a list of servers; when the
# primary dies the standby promotes itself (epoch 2) and running instances are
# kept; a restarted old primary is fenced by the first node heartbeat (stale,
# 503) and the CLI skips it; colony promote and colony ha.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
P=$("$(dirname "$0")/freeport"); S=$((P+1)); export COLONY_TOKEN=ha-$$-token COLONY_NODE_TIMEOUT_MS=1500
PU=http://127.0.0.1:$P; SU=http://127.0.0.1:$S; export COLONY_SERVER=$PU,$SU
COLONY_HOME=$T/p $C serve --port $P 2>/dev/null & PP=$!; PIDS="$PIDS $PP"
waitfor "curl -s -m 1 $PU/_health >/dev/null"
COLONY_HOME=$T/s $C serve --port $S --follow $PU --promote-after-ms 1500 2>/dev/null & SP=$!; PIDS="$PIDS $SP"
waitfor "curl -s -m 1 $SU/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
printf '{"name":"web","cmd":["sleep","120"]}' > $T/w.json; $C apply -f $T/w.json >/dev/null
echo s3 | $C secret set dbpass >/dev/null
waitfor '$C get | grep -q "\"state\":\"Running\""' || ko "running"
PID1=$($C get | grep -o '"pid":[0-9]*' | head -1)
$C ha | grep -q "\"server\":\"$PU\",\"state\":{\"role\":\"primary\",\"epoch\":1" && $C ha | grep -q "\"server\":\"$SU\",\"state\":{\"role\":\"standby\",\"epoch\":1" && ok "colony ha: primary and standby, epoch 1" || ko "ha: $($C ha)"
waitfor '[ -f $T/s/server/pods/web.json ] && [ -f $T/s/server/assign/web-0 ] && [ "$(cat $T/s/server/secrets/dbpass 2>/dev/null)" = s3 ]' && ok "standby copies pods, assignments and secrets" || ko "replica: $(ls -R $T/s/server | head -30)"
[ "$(stat -c %a $T/s/server/secrets/dbpass)" = 600 ] && ok "copied secrets stay owner-only" || ko "perm $(stat -c %a $T/s/server/secrets/dbpass)"
o=$(COLONY_SERVER=$SU $C get 2>&1); echo "$o" | grep -q "no primary" && ok "a standby refuses requests (503)" || ko "standby served: $o"
kill $PP
waitfor '$C ha | grep -q "\"server\":\"$SU\",\"state\":{\"role\":\"primary\",\"epoch\":2"' && ok "primary lost: the standby promoted itself (epoch 2)" || ko "promote: $($C ha)"
waitfor '$C get | grep -q "\"state\":\"Running\"" && $C nodes | grep -q Ready' && [ "$($C get | grep -o '"pid":[0-9]*' | head -1)" = "$PID1" ] && ok "the node moved to the new primary; the instance kept running (same pid)" || ko "after promote: $($C get)"
printf '{"name":"api","cmd":["sleep","120"]}' > $T/a.json; $C apply -f $T/a.json >/dev/null && waitfor '$C get | grep -q "\"pod\":\"api\",\"node\":\"n1\",\"state\":\"Running\""' && ok "the CLI (server list) writes to the new primary" || ko "apply after failover: $($C get)"
# the old primary comes back with its old state and epoch 1
COLONY_HOME=$T/p $C serve --port $P 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $PU/_health >/dev/null"
waitfor '$C ha | grep -q "\"server\":\"$PU\",\"state\":{\"role\":\"stale\""' && ok "a returning old primary is fenced by a node heartbeat (stale)" || ko "fence: $($C ha)"
$C get | grep -q '"pod":"api"' && ok "the CLI skips the stale server" || ko "cli after fence"
$C events 2>/dev/null | grep -q Promoted && ok "Promoted event" || ko "events"
# manual promotion of a fresh standby
COLONY_HOME=$T/s2 $C serve --port $((P+2)) --follow $SU 2>/dev/null & PIDS="$PIDS $!"
waitfor "[ -f $T/s2/server/pods/api.json ]" || ko "s2 sync"
$C promote http://127.0.0.1:$((P+2)) | grep -q '"role":"primary","epoch":3' && ok "colony promote: epoch 3" || ko "manual promote"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
