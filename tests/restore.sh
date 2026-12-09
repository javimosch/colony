#!/bin/sh
# M17: export -> fresh server -> import; the node reconnects and runs the same pods.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-rstest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=rs-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s1 $C serve --port $PORT 2>/dev/null & S1=$!; sleep 0.3
COLONY_HOME=$T/a $C node --name a --api-port 0 --interval 200 2>/dev/null & PIDS="$PIDS $!"
printf 'pw-%s' $$ | $C secret set db >/dev/null
printf '{"name":"keep","cmd":["sh","-c","exec sleep 300 # colony-rstest-%s"],"replicas":2,"secrets":["P=db"]}' $$ > $T/p.json; $C apply -f $T/p.json >/dev/null
waitfor '[ "$($C get | grep -o "\"state\":\"Running\"" | wc -l)" -eq 2 ]' || ko "initial run"
$C export > $T/plain.json; $C export --with-secrets > $T/full.json
grep -q "pw-$$" $T/plain.json && ko "plain export leaks secrets" || ok "export omits secrets by default"
grep -q "pw-$$" $T/full.json && ok "--with-secrets includes them" || ko "with-secrets"
kill $S1; sleep 0.3
COLONY_HOME=$T/s2 $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
[ "$($C get)" = "[]" ] && ok "fresh server is empty" || ko "not empty"
printf '{"pods":["{\\"name\\":\\"Bad\\"}"]}' > $T/bad.json; $C import -f $T/bad.json >/dev/null 2>&1; [ $? = 85 ] && ok "bad import refused, nothing written" || ko "bad import"
[ "$($C get)" = "[]" ] || ko "partial import"
$C import -f $T/full.json >/dev/null && ok "import" || ko "import"
waitfor '[ "$($C get | grep -o "\"state\":\"Running\"" | wc -l)" -eq 2 ]' && ok "pods Running again after restore" || ko "after restore: $($C get)"
sleep 3; [ "$(pgrep -f "colony-rstest-$$" | wc -l)" -eq 2 ] && ok "no duplicate instances" || { ko "dupes"; ps -eo pid,ppid,args | grep "[c]olony-rstest"; }
[ "$(cat $T/s2/server/secrets/db)" = "pw-$$" ] && ok "secret restored" || ko "secret"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
