#!/bin/sh
# kind stateful: stable names, a volume per replica, ordered start, each
# replica's own address in /colony/services.env; scale-down keeps volumes.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
REAP=$(cd "$(dirname "$0")" && pwd)/reap
AG=""; PIDS=""; trap 'kill $AG $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
P=$("$(dirname "$0")/freeport")
printf '{"name":"db","kind":"stateful","replicas":3,"volumes":["data:/data"],"expose":%s,"net":"host","cmd":["sh","-c","hostname > /data/id; exec sleep 60"],"ready":["test","-f","%s/go"],"probe_every_ms":100}' $P $T > $T/a.json
$C apply -f $T/a.json >/dev/null || ko "apply"
$C agent --interval 50 2>/dev/null & AG=$!
waitfor 'st db-0 | grep -q "\"state\":\"Running\""'; sleep 0.6
st db-1 | grep -q '"state":"Running"' && ko "db-1 started before db-0 was ready" || { st db-1 | grep -q 'waiting for db-0' && ok "db-1 waits for db-0 to be ready" || ko "db-1: $(st db-1)"; }
touch $T/go
waitfor '[ "$($C get | grep -o "\"state\":\"Running\"" | wc -l)" -eq 3 ]' && ok "all three start once each predecessor is ready" || ko "start: $($C get)"
waitfor '[ -f $T/l/volumes/data-db-2/id ]'
[ "$(cat $T/l/volumes/data-db-0/id $T/l/volumes/data-db-1/id $T/l/volumes/data-db-2/id | tr '\n' ' ')" = "db-0 db-1 db-2 " ] && ok "each replica has its own volume (data-db-N)" || ko "volumes: $(ls $T/l/volumes)"
waitfor 'grep -q "^COLONY_SVC_DB_2=127.0.0.1:[0-9]" $T/l/view/services.env' && grep -q "^COLONY_SVC_DB=" $T/l/view/services.env && grep -q "^COLONY_SVC_DB_0=" $T/l/view/services.env && ok "services.env names the pod and each replica" || ko "services.env: $(cat $T/l/view/services.env)"
sed 's/"replicas":3/"replicas":1/' $T/a.json > $T/b.json; $C apply -f $T/b.json >/dev/null
waitfor '[ "$($C get | grep -o "\"name\":\"db-[12]\"" | wc -l)" -eq 0 ]' && st db-0 | grep -q Running && [ -f $T/l/volumes/data-db-2/id ] && ok "scale-down removes the highest replicas, keeps their volumes" || ko "scale-down: $($C get)"
kill $AG; AG=""
# cluster: the scheduler places db-1 only after db-0 is ready
PORT=$(( P + 1 )); export COLONY_TOKEN=s-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/n2 $C node --name n2 --interval 100 2>/dev/null & PIDS="$PIDS $!"
printf '{"name":"kv","kind":"stateful","replicas":2,"volumes":["d:/d"],"cmd":["sleep","60"],"ready":["test","-f","%s/go2"],"probe_every_ms":100}' $T > $T/c.json
$C apply -f $T/c.json >/dev/null
waitfor 'st kv-0 | grep -q "\"state\":\"Running\""'; sleep 0.8
st kv-1 | grep -q '"state":"Pending".*waiting for kv-0' && ok "cluster: kv-1 Pending until kv-0 is ready" || ko "cluster gate: $(st kv-1)"
touch $T/go2
waitfor 'st kv-1 | grep -q "\"state\":\"Running\""' && ok "cluster: kv-1 placed after kv-0 became ready" || ko "cluster start: $(st kv-1)"
[ -d "$T/n1/volumes/d-kv-0" ] || [ -d "$T/n2/volumes/d-kv-0" ] && ok "cluster: per-replica volume d-kv-0" || ko "cluster volume"
printf '{"name":"x","kind":"statefull","cmd":["x"]}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "unknown kind refused" || ko "kind check"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
