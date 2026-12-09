#!/bin/sh
# Disaster recovery with snapshots: snapshot-copy sends a snapshot to another
# node (sha256-checked); when the holding node is lost, restore --node
# rebinds the volume to the node with the copy and restores it there; the
# pod, held until the restore is done, comes back with the snapshot's data;
# when the lost node returns its stale copy is removed.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""; N1=""; N2=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS $N1 $N2 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=sc-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_NODE_TIMEOUT_MS=1500 COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
node() { COLONY_HOME=$T/$1 $C node --name $1 --interval 100 --api-port $2 2>>$T/$1.err & eval "$3=\$!"; }
node n1 $((PORT+1)) N1; node n2 $((PORT+2)) N2
waitfor '[ "$($C nodes | grep -o "\"state\":\"Ready\"" | wc -l)" -eq 2 ]'
printf '{"name":"db","volumes":["store:/store"],"cmd":["sh","-c","[ -f /store/v ] || echo v1 > /store/v; exec sleep 30"]}' > $T/d.json; $C apply -f $T/d.json >/dev/null
waitfor 'st db-0 | grep -q Running'
A=$(st db-0 | grep -o '"node":"n[12]"' | cut -d'"' -f4); B=n1; [ "$A" = n1 ] && B=n2
waitfor '[ "$(cat $T/$A/volumes/store/v 2>/dev/null)" = v1 ]' || ko "v1"
$C volume snapshot store --name s1 >/dev/null; waitfor '$C volume snapshots store | grep -q "\"node\":\"$A\""' || ko "snapshot on $A"
echo after > $T/$A/volumes/store/v
o=$($C volume snapshot-copy store --name s1 --to $B); echo "$o" | grep -q "\"from\":\"$A\",\"to\":\"$B\"" || ko "copy: $o"
waitfor '$C volume snapshots store | grep -q "\"node\":\"$B\""' && cmp -s $T/$A/snapshots/store@s1.tar $T/$B/snapshots/store@s1.tar && ok "snapshot-copy: the same snapshot is now on $B" || ko "copy: $($C volume snapshots)"
$C events 2>/dev/null | grep -q SnapshotCopied && ok "SnapshotCopied event" || ko "event"
# lose node A
[ "$A" = n1 ] && kill $N1 || kill $N2
waitfor '$C nodes | grep -q "\"name\":\"'$A'\",\"state\":\"NotReady\""' || ko "$A NotReady"
o=$($C volume restore store --from s1 --node $B); echo "$o" | grep -q '"queued":"restore"' && ok "restore --node $B accepted with $A lost (pods held meanwhile)" || ko "restore: $o"
waitfor 'st db-0 | grep -q "\"node\":\"'$B'\",\"state\":\"Running\""' && [ "$(cat $T/$B/volumes/store/v)" = v1 ] && ok "db-0 runs on $B with the snapshot's data (v1, not the later write)" || ko "dr: $(st db-0) v=$(cat $T/$B/volumes/store/v 2>&1)"
$C volumes | grep -q "\"name\":\"store\",\"node\":\"$B\"" && ok "the volume is bound to $B" || ko "binding: $($C volumes)"
# A comes back: its stale copy goes
[ "$A" = n1 ] && node n1 $((PORT+1)) N1 || node n2 $((PORT+2)) N2
waitfor '[ ! -e $T/'$A'/volumes/store ]' && ok "the returning $A removes its stale copy" || ko "stale: $(ls $T/$A/volumes)"
o=$($C volume snapshot-copy store --name nope --to $B 2>&1); echo "$o" | grep -q "no other node" && ok "copy of an unknown snapshot refused" || ko "unknown: $o"
$C delete db >/dev/null; waitfor '[ -z "$(st db-0)" ]'
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
