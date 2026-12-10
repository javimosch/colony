#!/bin/sh
# Turning --sync-writes on must seed the log exactly once, however many requests
# reach the new primary at the same moment. A second seed carries a stale or
# half-written copy of the state and erases what was acknowledged in between.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
rm -rf -- /tmp/colony-tests/synclog-seed; mkdir -p /tmp/colony-tests/synclog-seed; T=/tmp/colony-tests/synclog-seed
PIDS=""; LOAD=""; REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $LOAD $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
export COLONY_TOKEN=s-$$; unset COLONY_SERVER
PA=$("$(dirname "$0")/freeport"); PB=$((PA+1)); PC=$((PA+2))
U() { echo http://127.0.0.1:$1; }
FL="--lease-ms 800 --election-ms 1000-1600 --sync-writes"
srv() { d=$1; p=$2; ps=$3; shift 3; COLONY_HOME=$T/$d $C serve --port $p --advertise $(U $p) --peers $ps $FL "$@" >$T/$d.log 2>&1 & PIDS="$PIDS $!"; }
mkdir -p $T/A/server/volumes; i=0; while [ $i -lt 60 ]; do echo n1 > $T/A/server/volumes/v$i; i=$((i+1)); done
srv A $PA "$(U $PB),$(U $PC)" --bootstrap
# many clients writing before, during and after the first election
for k in 0 1 2 3 4 5 6 7; do
  ( n=0; while [ $n -lt 150 ]; do curl -s -m 2 -o /dev/null -w "%{http_code} $k\n" -X POST -H "Authorization: Bearer $COLONY_TOKEN" "$(U $PA)/v1/volumes/v$k/snapshot?name=s$n" >> $T/codes.$k; n=$((n+1)); sleep 0.05; done ) & LOAD="$LOAD $!"
done
srv B $PB "$(U $PA),$(U $PC)"; srv C $PC "$(U $PA),$(U $PB)"
sleep 8; kill $LOAD 2>/dev/null; sleep 1
grep -q "^200" $T/codes.* || ko "no write was ever acknowledged"
for d in A B C; do
  n=$(cat $T/$d/server/log/0* 2>/dev/null | grep -o '"k":"reset"' | wc -l)
  [ $n -le 1 ] || ko "$d: the log holds $n seeds"
  v=$(ls $T/$d/server/volumes | wc -l); [ $v -eq 60 ] || ko "$d: $v of 60 volume bindings"
done
[ $fails -eq 0 ] && { ok "one seed, every binding on every server"; echo PASS; } || { echo "$fails failed"; exit 1; }
