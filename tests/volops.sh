#!/bin/sh
# Volume operations: subPath (NAME/sub:/target), scratch dirs (emptyDir),
# colony volumes (size, users), volume delete (refused while used; links out
# of the volume are removed as links, never followed), volume move between
# nodes (streamed, sha256-checked; pods stop, data arrives, binding and pods
# follow, the old copy is removed).
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
AG=""; PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
printf '{"name":"sub","volumes":["data/conf/app:/conf"],"cmd":["sh","-c","echo in-sub > /conf/x; exec sleep 60"]}' > $T/a.json
printf '{"name":"scr","scratch":["/cache"],"cmd":["sh","-c","echo n=$(ls /cache | wc -l); touch /cache/f; sleep 0.3; exit 1"]}' > $T/b.json
$C apply -f $T/a.json >/dev/null && $C apply -f $T/b.json >/dev/null || ko "apply"
$C agent --interval 50 2>/dev/null & AG=$!
waitfor '[ -f $T/l/volumes/data/conf/app/x ]' && ok "subPath: data/conf/app mounted at /conf" || ko "subpath: $(find $T/l/volumes)"
waitfor '[ "$(grep -c "n=0" $T/l/logs/scr-0.log 2>/dev/null)" -ge 2 ]' && ! grep -q "n=1" $T/l/logs/scr-0.log && ok "scratch: empty at every start" || ko "scratch: $(cat $T/l/logs/scr-0.log)"
waitfor '$C volumes | grep -q "\"name\":\"data\",\"node\":\"local\",\"size_kb\":[0-9]*,\"used_by\":\[\"sub-0\"\]"' && ok "volumes: size and users" || ko "list: $($C volumes)"
$C volume delete data >/dev/null 2>&1; [ $? = 100 ] && [ -f $T/l/volumes/data/conf/app/x ] && ok "delete refused while a pod uses it" || ko "delete in use"
# sentinel outside the volume (inside this test's own temp dir): links to it must not be followed
mkdir -p $T/keep; echo precious > $T/keep/f
ln -s $T/keep $T/l/volumes/data/link; mkdir -p $T/l/volumes/data/deep; ln -s $T/keep $T/l/volumes/data/deep/link2
$C delete sub >/dev/null; $C delete scr >/dev/null
waitfor '[ -z "$(st sub-0)" ] && [ -z "$(st scr-0)" ]'; sleep 0.3
$C volume delete data >/dev/null && [ ! -e $T/l/volumes/data ] && [ "$(cat $T/keep/f)" = precious ] && ok "delete removes the data; links out of it are not followed" || ko "delete: $(ls -la $T/l/volumes) keep=$(cat $T/keep/f 2>&1)"
[ ! -e $T/l/run/scr-0.scratch ] && ok "scratch removed with its instance" || ko "scratch left: $(ls $T/l/run)"
for bad in '"volumes":["d/../x:/x"]' '"volumes":["d//x:/x"]' '"scratch":["/tmp"]' '"scratch":["/a/b"]' '"scratch":["/d"],"volumes":["v:/d"]'; do
  printf '{"name":"x","cmd":["x"],%s}' "$bad" > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] || ko "accepted $bad"; done; ok "bad subPath and scratch refused"
kill $AG; AG=""
# cluster: move a volume between nodes
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=v-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 --api-port $((PORT+1)) 2>$T/n1.err & PIDS="$PIDS $!"
COLONY_HOME=$T/n2 $C node --name n2 --interval 100 --api-port $((PORT+2)) 2>$T/n2.err & PIDS="$PIDS $!"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 2 ]'
printf '{"name":"db","volumes":["store:/store"],"cmd":["sh","-c","[ -f /store/born ] || head -c 300000 /dev/urandom > /store/born; mkdir -p /store/d; hostname >> /store/d/log; exec sleep 60"]}' > $T/d.json
$C apply -f $T/d.json >/dev/null
waitfor 'st db-0 | grep -q Running'
FROM=$(st db-0 | grep -o '"node":"n[12]"' | cut -d'"' -f4); TO=n1; [ "$FROM" = n1 ] && TO=n2
waitfor '[ -f $T/$FROM/volumes/store/born ]'; SUM=$(sha256sum < $T/$FROM/volumes/store/born)
r=$($C volume move store --to $FROM 2>&1); echo "$r" | grep -q "already on" && ok "move to the same node refused" || ko "same node: $r"
$C volume move store --to $TO >/dev/null || ko "move"; MV0=$(date +%s%N)
waitfor 'st db-0 | grep -q Running && st db-0 | grep -q "\"node\":\"$TO\""'; echo "     move took $(( ($(date +%s%N)-MV0)/1000000 )) ms"
st db-0 | grep -q "\"node\":\"$TO\"" && st db-0 | grep -q Running && [ "$(sha256sum < $T/$TO/volumes/store/born)" = "$SUM" ] && [ "$(grep -c . $T/$TO/volumes/store/d/log)" -ge 2 ] && ok "moved $FROM -> $TO: data intact (sha256), the pod runs on $TO with its history" || ko "move: $(st db-0) $(ls $T/$TO/volumes 2>&1)"
waitfor '[ ! -e $T/$FROM/volumes/store ]' && ok "the copy on $FROM is removed after the move" || ko "old copy: $(ls $T/$FROM/volumes)"
$C volumes | grep -q "\"name\":\"store\",\"node\":\"$TO\"" && $C events 2>/dev/null | grep -q VolumeMoved && ok "binding and events follow (VolumeMoved)" || ko "binding: $($C volumes)"
$C delete db >/dev/null; waitfor '[ -z "$(st db-0)" ]'; sleep 0.3
$C volume delete store >/dev/null && waitfor '[ ! -e $T/$TO/volumes/store ]' && ok "cluster delete removes the data on $TO" || ko "cluster delete: $($C volumes) $(ls $T/$TO/volumes)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
