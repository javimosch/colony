#!/bin/sh
# HA must never destroy a server's own state (docs/ha-quorum-step2b.md item 0).
# Every case starts from NON-EMPTY, DIFFERENT state: joining a group, a server
# of another group, upgrading a single server, turning --sync-writes on later,
# and the two-server --follow.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
rm -rf -- /tmp/colony-tests/join; mkdir -p /tmp/colony-tests/join; T=/tmp/colony-tests/join
PIDS=""; REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { _n=$2; _i=0; while [ $_i -lt $_n ]; do eval "$1" && return 0; sleep 0.2; _i=$((_i+1)); done; return 1; }
export COLONY_TOKEN=j-$$; unset COLONY_SERVER
PA=$("$(dirname "$0")/freeport"); PB=$((PA+1)); PC=$((PA+2)); PD=$((PA+3))
U() { echo http://127.0.0.1:$1; }
FL="--lease-ms 800 --election-ms 1000-1600"
# srv DIR PORT PEERS flags...
srv() { d=$1; p=$2; ps=$3; shift 3; COLONY_HOME=$T/$d $C serve --port $p --advertise $(U $p) --peers $ps $FL "$@" >$T/$d.log 2>&1 & eval "PID_$d=$!"; PIDS="$PIDS $!"; }
stop() { eval "kill \$PID_$1; wait \$PID_$1" 2>/dev/null; }
role() { cat $T/$1/server/role 2>/dev/null; }
state() { mkdir -p $T/$1/server/pods $T/$1/server/secrets; echo "{\"name\":\"$2\",\"cmd\":[\"sleep\",\"1\"],\"replicas\":0}" > $T/$1/server/pods/$2.json; echo s3cret > $T/$1/server/secrets/$2; }
has() { [ -e $T/$1/server/pods/$2.json ] && [ -e $T/$1/server/secrets/$2 ]; }
refuses() { d=$1; p=$2; shift 2; COLONY_HOME=$T/$d timeout 8 $C serve --port $p "$@" >$T/$d.out 2>&1; [ $? = 80 ]; }
AB="$(U $PB),$(U $PC)"; BB="$(U $PA),$(U $PC)"; CB="$(U $PA),$(U $PB)"
# 1. the reproduction: two empty servers, then one with state
srv B $PB $BB; srv C $PC $CB
state A important
sleep 2.5
[ "$(role B)" != primary ] && [ "$(role C)" != primary ] && ok "empty servers without a group never elect among themselves" || ko "empty group elected: B=$(role B) C=$(role C)"
refuses A $PA --advertise $(U $PA) --peers $AB && has A important && grep -q "not a member" $T/A.out && ok "a server with state refuses to join without being told which state wins, and keeps it" || ko "join: $(cat $T/A.out | tail -2)"
srv A $PA $AB --bootstrap
waitfor '[ "$(role A)" = primary ] && has B important && has C important' 60 && has A important && ok "--bootstrap: its state becomes the group's and reaches the empty servers" || ko "bootstrap: A=$(role A) B=$(ls $T/B/server/pods 2>/dev/null) C=$(ls $T/C/server/pods 2>/dev/null)"
# 2. a server with different state replaces C
stop C; state D other
refuses D $PC --advertise $(U $PC) --peers $CB && has D other && ok "a server with other state refuses to join a running group" || ko "D joined: $(tail -2 $T/D.out)"
srv D $PC $CB --discard-state
waitfor 'has D important' 60 && ls $T/D/server/aside/discarded-*/pods/other.json >/dev/null 2>&1 && [ "$(cat $T/D/server/aside/discarded-*/secrets/other)" = s3cret ] && ok "--discard-state joins, and the old state is set aside, not deleted" || ko "discard: $(ls -R $T/D/server 2>/dev/null | head -20)"
# 3. a server of ANOTHER group pointed at this one
stop D
srv E $PC "$(U $((PA+8))),$(U $((PA+9)))" --bootstrap; sleep 0.5; stop E; state E foreign
srv E $PC $CB
sleep 2.5
has E foreign && [ ! -e $T/E/server/pods/important.json ] && [ "$(role A)$(role B)" != "standbystandby" ] && ok "a server of another group is neither overwritten nor disturbs this one" || ko "foreign: E=$(ls $T/E/server/pods) A=$(role A) B=$(role B)"
stop E; stop A; stop B
# 4. --sync-writes turned on later, over existing volume bindings
for d in A B; do mkdir -p $T/$d/server/volumes; done
echo n1 > $T/A/server/volumes/data; echo stale > $T/B/server/volumes/gone
# B holds an old copy (it stopped long before A did)
echo 1 > $T/B/server/snap_stamp; echo 1 > $T/B/server/snap_term
rm -rf $T/D; rm -f $T/A/server/role $T/B/server/role
srv D $PC $CB --sync-writes; srv A $PA $AB --sync-writes; srv B $PB $BB --sync-writes
waitfor '[ "$(role A)" = primary ] || [ "$(role B)" = primary ]' 60
LD=A; [ "$(role B)" = primary ] && LD=B
vols() { ls $T/$1/server/volumes 2>/dev/null | tr '\n' ' '; }
# whichever of A and B leads, all three must end with exactly its bindings (D was wiped)
waitfor '[ -n "$(vols '$LD')" ] && [ "$(vols A)" = "$(vols B)" ] && [ "$(vols A)" = "$(vols D)" ]' 60 && [ "$(vols $LD)" = "data " ] && ok "enabling --sync-writes: the bindings of the freshest copy are seeded into the log and reach every server" || ko "seed: leader=$LD A=[$(vols A)] B=[$(vols B)] D=[$(vols D)]"
stop A; stop B; stop D
# 5. upgrading one plain server (v1.11.0 layout) to a group
COLONY_HOME=$T/S $C serve --port $PD >$T/S.log 2>&1 & S=$!; PIDS="$PIDS $S"; waitfor 'curl -s -m 1 $(U $PD)/_health >/dev/null' 30
printf '{"name":"legacy","cmd":["sleep","1"],"replicas":0}' > $T/p.json; COLONY_SERVER=$(U $PD) $C apply -f $T/p.json >/dev/null 2>&1; echo v | COLONY_SERVER=$(U $PD) $C secret set legacy >/dev/null 2>&1
kill $S; wait $S 2>/dev/null
refuses S $PD --advertise $(U $PD) --peers $AB && [ -e $T/S/server/pods/legacy.json ] && ok "an upgraded server is not put in a group without --bootstrap" || ko "upgrade: $(tail -2 $T/S.out)"
srv F $PB "$(U $PD),$(U $PC)"; srv S $PD "$(U $PB),$(U $PC)" --bootstrap
waitfor '[ "$(role S)" = primary ] && [ -e $T/F/server/pods/legacy.json ]' 60 && [ -e $T/S/server/pods/legacy.json ] && ok "upgrade with --bootstrap keeps and shares the old state" || ko "upgrade: S=$(role S) F=$(ls $T/F/server/pods 2>/dev/null)"
stop F; stop S
# 6. the two-server --follow
state G mine
refuses G $PD --follow $(U $PA) && has G mine && ok "--follow refuses a server with state that was never a standby" || ko "follow: $(tail -2 $T/G.out)"
follow() { d=$1; p=$2; u=$3; shift 3; COLONY_HOME=$T/$d $C serve --port $p --follow $u "$@" >$T/$d.log 2>&1 & eval "PID_$d=$!"; PIDS="$PIDS $!"; }
state P kept
COLONY_HOME=$T/P $C serve --port $PA >$T/P.log 2>&1 & PID_P=$!; PIDS="$PIDS $PID_P"; waitfor 'curl -s -m 1 $(U $PA)/_health >/dev/null' 30
follow G $PD $(U $PA) --discard-state
waitfor 'has G kept' 40 && ls $T/G/server/aside/discarded-*/pods/mine.json >/dev/null 2>&1 && ok "--follow --discard-state sets the old state aside and mirrors" || ko "follow discard: $(ls -R $T/G/server | head)"
# the primary loses its disk and comes back empty: the standby mirrors it, but saves what it had
stop P; rm -rf $T/P; COLONY_HOME=$T/P $C serve --port $PA >$T/P.log 2>&1 & PID_P=$!; PIDS="$PIDS $PID_P"
waitfor 'ls $T/G/server/aside/copy-*/pods/kept.json >/dev/null 2>&1' 40 && ok "a wiped primary: the standby keeps a copy of what the mirror removes" || ko "wiped primary: $(ls -R $T/G/server | head -20)"
# 7. a NEW group with --sync-writes over existing bindings: whatever the order of
# elections, only the creator's state may seed the log
stop P; stop G
for d in H I J; do rm -rf $T/$d; done; mkdir -p $T/H/server/volumes; i=0; while [ $i -lt 20 ]; do echo n1 > $T/H/server/volumes/v$i; i=$((i+1)); done
srv I $PB "$(U $PA),$(U $PC)" --sync-writes; srv J $PC "$(U $PA),$(U $PB)" --sync-writes; sleep 0.5
srv H $PA "$(U $PB),$(U $PC)" --sync-writes --bootstrap
count() { ls $T/$1/server/volumes 2>/dev/null | wc -l; }
waitfor '[ $(count I) -eq 20 ] && [ $(count J) -eq 20 ]' 60 && sleep 3 && [ $(count H) -eq 20 ] && ok "a new --sync-writes group keeps the creator's 20 bindings everywhere" || ko "new sync group: H=$(count H) I=$(count I) J=$(count J)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
