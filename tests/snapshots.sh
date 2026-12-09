#!/bin/sh
# Volume snapshots: take one of a live volume (its users paused while it is
# packed, then resumed), list, restore (refused while in use; sha256 checked;
# the volume comes back exactly), delete; locally and on a cluster, where the
# server queues the operation for the node that holds the volume.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
AG=""; PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
# counts upward into /data/n, one line per 0.05 s
printf '{"name":"ctr","volumes":["data:/data"],"cmd":["sh","-c","i=$(wc -l < /data/n 2>/dev/null || echo 0); while :; do i=$((i+1)); echo $i >> /data/n; sleep 0.05; done"]}' > $T/c.json
$C apply -f $T/c.json >/dev/null
$C agent --interval 100 2>/dev/null & AG=$!
waitfor "[ \"\$(cat $T/l/volumes/data/n 2>/dev/null | wc -l)\" -ge 20 ]" || ko "counter"
$C volume snapshot data --name one | grep -q '"snapshot":"data@one"' && ok "snapshot of a live volume" || ko "take"
n1=$(tar -xOf $T/l/snapshots/data@one.tar ./n | wc -l)
tar -xOf $T/l/snapshots/data@one.tar ./n | awk 'NR!=$1{bad=1} END{exit bad}' && ok "consistent: $n1 lines, no torn write" || ko "torn"
p=$(st ctr-0 | grep -o '"pid":[0-9]*' | cut -d: -f2); n2=$(wc -l < $T/l/volumes/data/n); sleep 0.6
[ "$(wc -l < $T/l/volumes/data/n)" -gt "$n2" ] && [ "$(st ctr-0 | grep -o '"pid":[0-9]*' | cut -d: -f2)" = "$p" ] && ok "the pod was resumed (same pid, still writing)" || ko "resume"
$C volume snapshots | grep -q '"volume":"data","snapshot":"one","node":"local","bytes":[1-9]' && ok "snapshots lists it" || ko "list: $($C volume snapshots)"
$C volume restore data --from one >/dev/null 2>&1; [ $? = 100 ] && ok "restore refused while a pod uses the volume" || ko "restore in use"
$C delete ctr >/dev/null; waitfor '[ -z "$(st ctr-0)" ]'; sleep 0.3
$C volume restore data --from one >/dev/null && [ "$(wc -l < $T/l/volumes/data/n)" = "$n1" ] && ok "restore brings the volume back exactly ($n1 lines)" || ko "restore: $(wc -l < $T/l/volumes/data/n) vs $n1"
echo x >> $T/l/snapshots/data@one.tar; $C volume restore data --from one >/dev/null 2>&1; [ $? = 92 ] && ok "a damaged snapshot fails its sha256 check" || ko "sha check"
$C volume snapshot-delete data --name one >/dev/null && [ ! -e $T/l/snapshots/data@one.tar ] && ok "snapshot-delete" || ko "delete"
kill $AG; AG=""
# cluster
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=sn-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 --api-port $((PORT+1)) 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
printf '{"name":"db","volumes":["store:/store"],"cmd":["sh","-c","echo v1 > /store/v; exec sleep 60"]}' > $T/d.json; $C apply -f $T/d.json >/dev/null
waitfor '[ "$(cat $T/n1/volumes/store/v 2>/dev/null)" = v1 ]' || ko "db"
$C volume snapshot store --name day1 | grep -q '"queued":"take"' && waitfor '$C volume snapshots store | grep -q "\"snapshot\":\"day1\",\"node\":\"n1\""' && ok "cluster: snapshot queued to the holding node and listed" || ko "cluster take: $($C volume snapshots)"
o=$($C volume restore store --from day1 2>&1); echo "$o" | grep -q "used by db-0" && ok "cluster: restore refused while used" || ko "cluster in use: $o"
$C delete db >/dev/null; waitfor '[ -z "$(st db-0)" ]'
echo v2 > $T/n1/volumes/store/v
$C volume restore store --from day1 >/dev/null && waitfor '[ "$(cat $T/n1/volumes/store/v)" = v1 ]' && ok "cluster: restore done on the node" || ko "cluster restore: $(cat $T/n1/volumes/store/v)"
waitfor '$C events 2>/dev/null | grep -q SnapshotDone' && waitfor '[ -z "$(ls $T/s/server/vsnap 2>/dev/null)" ]' && ok "cluster: operations finish and leave the queue (SnapshotDone)" || ko "queue: $(ls $T/s/server/vsnap)"
$C volume snapshot-delete store --name day1 >/dev/null && waitfor '! $C volume snapshots | grep -q day1' && ok "cluster: snapshot-delete" || ko "cluster delete"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
