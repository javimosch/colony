#!/bin/sh
# M3: a service port round-robins across instances, locally and across 2 nodes.
set -u
R=$(cd "$(dirname "$0")/.." && pwd); C=$R/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "whoami.py.*colony-stest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
SP=$("$(dirname "$0")/freeport")
cp $R/examples/whoami.py $T/
spec() { printf '{"name":"who","cmd":["python3","/app/whoami.py","colony-stest-%s"],"binds":["%s:/app"],"replicas":%s,"net":"host","expose":%s,"probe":["sh","-c","exit 0"]}' $$ $T $1 $SP > $T/who.json; }
seen() { i=0; while [ $i -lt 12 ]; do curl -s --max-time 1 http://$1:$SP/; i=$((i+1)); done | sort -u | tr '\n' ' '; }
waitn() { i=0; while [ $i -lt 50 ]; do [ "$(seen $1 | wc -w)" -ge "$2" ] && return 0; sleep 0.2; i=$((i+1)); done; return 1; }

# local mode
export COLONY_HOME=$T/l COLONY_PORT_BASE=$(( SP + 100 )); unset COLONY_SERVER
spec 2; $C apply -f $T/who.json >/dev/null
$C agent --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitn 127.0.0.1 2 && ok "local: service spreads over 2 instances ($(seen 127.0.0.1))" || ko "local spread: $(seen 127.0.0.1)"
printf '{"name":"bad","cmd":["x"],"expose":80}' > $T/bad.json
$C apply -f $T/bad.json >/dev/null 2>&1 && ko "expose without net host refused" || ok "expose without net host refused"
kill $PIDS; PIDS=""; sleep 1.2; pkill -f "whoami.py.*colony-stest-$$"; sleep 0.3

# cluster: 2 nodes on one host, services on 127.0.0.1 (a) and 127.0.0.2 (b)
export COLONY_TOKEN=s-$$ COLONY_SERVER=http://127.0.0.1:$(( SP + 1 ))
COLONY_HOME=$T/s $C server --port $(( SP + 1 )) 2>/dev/null & PIDS="$PIDS $!"
sleep 0.3
COLONY_HOME=$T/a COLONY_PORT_BASE=$(( SP + 200 )) $C node --name a --interval 200 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/b COLONY_PORT_BASE=$(( SP + 300 )) $C node --name b --svc-host 127.0.0.2 --interval 200 2>/dev/null & PIDS="$PIDS $!"
spec 4; $C apply -f $T/who.json >/dev/null
waitn 127.0.0.1 4 && ok "cluster: node a's proxy reaches all 4 instances" || ko "via a: $(seen 127.0.0.1)"
waitn 127.0.0.2 4 && ok "cluster: node b's proxy reaches all 4 instances" || ko "via b: $(seen 127.0.0.2)"
spec 1; $C apply -f $T/who.json >/dev/null
i=0; while [ $i -lt 30 ] && [ "$(seen 127.0.0.1 | wc -w)" -ne 1 ]; do sleep 0.3; i=$((i+1)); done
[ "$(seen 127.0.0.1 | wc -w)" -eq 1 ] && ok "scale to 1: proxy follows" || ko "after scale down: $(seen 127.0.0.1)"

[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
