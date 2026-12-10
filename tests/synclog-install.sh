#!/bin/sh
# A server that dies in the middle of installing a snapshot must not keep the
# half-written state: it counts as holding nothing and is sent the state again.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
rm -rf -- /tmp/colony-tests/synclog-install; mkdir -p /tmp/colony-tests/synclog-install; T=/tmp/colony-tests/synclog-install
PIDS=""; REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { _n=$2; _i=0; while [ $_i -lt $_n ]; do eval "$1" && return 0; sleep 0.2; _i=$((_i+1)); done; return 1; }
export COLONY_HA_CHECK=1 COLONY_TOKEN=i-$$; unset COLONY_SERVER
PA=$("$(dirname "$0")/freeport"); PB=$((PA+1)); PC=$((PA+2))
U() { echo http://127.0.0.1:$1; }
FL="--lease-ms 800 --election-ms 1000-1600 --sync-writes --log-keep 3"
srv() { d=$1; p=$2; ps=$3; shift 3; COLONY_HOME=$T/$d $C serve --port $p --advertise $(U $p) --peers $ps $FL "$@" >>$T/$d.log 2>&1 & eval "PID_$d=$!"; PIDS="$PIDS $!"; }
mkdir -p $T/A/server/volumes; i=0; while [ $i -lt 30 ]; do echo n1 > $T/A/server/volumes/v$i; i=$((i+1)); done
srv A $PA "$(U $PB),$(U $PC)" --bootstrap; srv B $PB "$(U $PA),$(U $PC)"; srv C $PC "$(U $PA),$(U $PB)"
count() { ls $T/$1/server/$2 2>/dev/null | wc -l; }
waitfor '[ $(count C volumes) -eq 30 ]' 60 || ko "C never got the state"
# stop C, move the log past what it holds, then start it to die mid-install
kill $PID_C; wait $PID_C 2>/dev/null
# a write is retried on every server until the primary takes it (C may have led)
post() { for r in 1 2 3 4 5 6 7 8 9 10; do for p in $PA $PB; do [ "$(curl -s -m 4 -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $COLONY_TOKEN" "$(U $p)/v1/volumes/v$1/snapshot?name=s$1")" = 200 ] && return 0; done; sleep 0.3; done; return 1; }
i=0; while [ $i -lt 12 ]; do post $i || ko "write $i never acknowledged"; i=$((i+1)); done
export COLONY_HA_CRASH_INSTALL=1; srv C $PC "$(U $PA),$(U $PB)"; unset COLONY_HA_CRASH_INSTALL
waitfor '! kill -0 $PID_C 2>/dev/null' 60 && [ -e $T/C/server/crashed_install ] || ko "C did not die mid-install"
[ ! -e $T/C/server/member_ready ] && [ "$(cat $T/C/server/log_applied)" = 0 ] && ok "a server killed mid-install holds no state it counts (not eligible, applied 0)" || ko "mid-install: applied=$(cat $T/C/server/log_applied) ready=$(ls $T/C/server/member_ready 2>/dev/null)"
srv C $PC "$(U $PA),$(U $PB)"
waitfor '[ $(count C volumes) -eq 30 ] && [ $(count C vsnap) -eq $(count A vsnap) ] && [ -e $T/C/server/member_ready ]' 100 && ok "restarted, it is sent the whole state again" || ko "after restart: volumes=$(count C volumes) vsnap=$(count C vsnap)/$(count A vsnap) ready=$(ls $T/C/server/member_ready 2>/dev/null | wc -l) applied=$(cat $T/C/server/log_applied) base=$(cat $T/C/server/log_base) role=$(cat $T/C/server/role) alive=$(kill -0 $PID_C 2>/dev/null && echo y || echo n) viol=$(cat $T/C/server/check.violation 2>/dev/null)"
ls $T/*/server/check.violation >/dev/null 2>&1 && ko "invariant: $(cat $T/*/server/check.violation)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
