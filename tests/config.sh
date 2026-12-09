#!/bin/sh
# M6: env + secrets reach the jail, never appear in ps/get; rotation rolls; cluster delivery.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-ctest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
export COLONY_HOME=$T/l; unset COLONY_SERVER
POD='{"name":"cfg","cmd":["sh","-c","echo \"mode=$MODE pw=$DB_PW\"; exec sleep 300 # colony-ctest-'$$'"],"env":["MODE=prod"],"secrets":["DB_PW=db-pass"]}'
echo "$POD" > $T/p.json; $C apply -f $T/p.json >/dev/null
$C agent --interval 100 2>/dev/null & PIDS="$PIDS $!"
i=0; until $C get | grep -q '"reason":"secret not found: db-pass"' || [ $i -gt 40 ]; do sleep 0.1; i=$((i+1)); done
$C get | grep -q '"reason":"secret not found: db-pass"' && ok "missing secret -> Pending reason" || ko "missing secret: $($C get)"
printf 's3cr3t-one' | $C secret set db-pass >/dev/null
i=0; until grep -q "pw=s3cr3t-one" $T/l/logs/cfg-0.log 2>/dev/null || [ $i -gt 40 ]; do sleep 0.1; i=$((i+1)); done
grep -q "mode=prod pw=s3cr3t-one" $T/l/logs/cfg-0.log && ok "env and secret reach the jail" || ko "jail env: $(cat $T/l/logs/cfg-0.log)"
ps -eo args | grep -q "[s]3cr3t-one" && { ko "secret visible in ps"; ps -eo pid,args | grep "[s]3cr3t-one"; } || ok "secret not on any command line"
$C get | grep -q "s3cr3t" && ko "secret in get" || ok "secret not in get"
$C secret list | grep -q '"db-pass"' && ok "secret list shows names" || ko "secret list"
[ "$(stat -c %a $T/l/secrets/db-pass)" = "600" ] && ok "secret file mode 0600" || ko "secret mode"
printf 's3cr3t-two' | $C secret set db-pass >/dev/null
i=0; until grep -q "pw=s3cr3t-two" $T/l/logs/cfg-0.log 2>/dev/null || [ $i -gt 60 ]; do sleep 0.1; i=$((i+1)); done
grep -q "pw=s3cr3t-two" $T/l/logs/cfg-0.log && ok "secret rotation rolls the instance" || ko "rotation"
echo | $C secret set x >/dev/null 2>&1; printf '' | $C secret set y >/dev/null 2>&1; [ $? = 82 ] && ok "empty secret refused (82)" || ko "empty secret"
printf '{"name":"b","cmd":["x"],"env":["lower=1"]}' > $T/b.json; $C apply -f $T/b.json >/dev/null 2>&1; [ $? = 85 ] && ok "bad env name refused (85)" || ko "bad env"
kill $PIDS; PIDS=""; sleep 0.5; pkill -f "colony-ctest-$$"; sleep 0.3

# cluster: the server ships only referenced secrets to the node that needs them
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=c-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/n $C node --name n --interval 200 2>/dev/null & PIDS="$PIDS $!"
printf 'cluster-pw' | $C secret set db-pass >/dev/null
printf 'unused' | $C secret set other >/dev/null
$C apply -f $T/p.json >/dev/null
i=0; until grep -q "pw=cluster-pw" $T/n/logs/cfg-0.log 2>/dev/null || [ $i -gt 40 ]; do sleep 0.1; i=$((i+1)); done
grep -q "pw=cluster-pw" $T/n/logs/cfg-0.log && ok "cluster: secret delivered to the node" || ko "cluster secret"
[ -f $T/n/secrets/other ] && ko "unreferenced secret shipped" || ok "cluster: unreferenced secret not shipped"
$C secret list | grep -q '"other"' && ok "cluster: secret list" || ko "cluster list"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
