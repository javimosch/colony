#!/bin/sh
# M12: every pod sees COLONY_SVC_<NAME>=host:port for the services known when it starts.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX)
export COLONY_HOME=$T COLONY_PORT_BASE=$(( 33000 + $$ % 2000 * 4 )); unset COLONY_SERVER
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "colony-dtest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
SP=$("$(dirname "$0")/freeport")
printf '{"name":"my-api","cmd":["sh","-c","exec sleep 300 # colony-dtest-%s"],"net":"host","expose":%s}' $$ $SP > $T/a.json
$C apply -f $T/a.json >/dev/null
$C agent --interval 100 2>/dev/null & AG=$!
sleep 0.8
printf '{"name":"cli","cmd":["sh","-c","echo \\"api=$COLONY_SVC_MY_API\\"; exec sleep 300 # colony-dtest-%s"]}' $$ > $T/c.json
$C apply -f $T/c.json >/dev/null
i=0; until grep -q "api=" $T/logs/cli-0.log 2>/dev/null || [ $i -gt 30 ]; do sleep 0.1; i=$((i+1)); done
grep -q "api=127.0.0.1:$SP" $T/logs/cli-0.log && ok "COLONY_SVC_MY_API injected" || ko "env: $(cat $T/logs/cli-0.log 2>/dev/null)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
