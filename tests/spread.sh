#!/bin/sh
# topologySpreadConstraints for a pod's own replicas: with maxSkew 1 over the
# zone label, 4 replicas on nodes a,b (eu) and c (us) land 2 + 2, where plain
# balancing would give 3 + 1; a soft (ScheduleAnyway) constraint only prefers.
# Also DaemonSet-kind pods and taints: one instance per node, the tainted
# node only for a daemon that tolerates it.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 60 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=sp-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --label zone=eu --interval 100 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/b $C node --name b --label zone=eu --interval 100 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/c $C node --name c --label zone=us --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 3 ]'
ap() { printf '%s' "$2" > $T/$1.json; $C apply -f $T/$1.json >/dev/null || ko "apply $1"; }
inzone() { $C get | grep -o "\"name\":\"$1-[0-9]\"[^}]*\"node\":\"[a-z]\"" | grep -o '"node":"[a-z]"' | cut -d'"' -f4 | grep -c "^$2\$"; }
ap even '{"name":"even","replicas":4,"cmd":["sleep","60"],"spread_skew":1,"spread_key":"zone","spread_hard":true}'
waitfor '[ "$($C get | grep -o "\"name\":\"even-[0-9]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 4 ]'
us=$(inzone even c); [ "$us" = 2 ] && ok "maxSkew 1 over zone: 2 replicas in us, 2 in eu" || ko "even: us=$us $($C get | head -c 600)"
$C delete even >/dev/null; sleep 0.5
# an untolerable node in a third zone stays an empty domain (taints do not
# remove it, as in Kubernetes), so a hard maxSkew 1 holds a third replica back
COLONY_HOME=$T/d $C node --name d --label zone=af --taint k=v:NoSchedule --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 4 ]'
ap held '{"name":"held","replicas":3,"cmd":["sleep","60"],"spread_skew":1,"spread_key":"zone","spread_hard":true}'
waitfor '[ "$($C get | grep -o "\"name\":\"held-[0-9]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 2 ]'; sleep 1
[ "$($C get | grep -o '"name":"held-[0-9]"[^}]*"state":"Running"' | wc -l)" = 2 ] && $C get | grep -o '"name":"held-[0-9]"[^}]*' | grep -q 'Pending.*topology spread' && ok "hard maxSkew: the third replica waits (reason: topology spread)" || ko "held: $($C get | head -c 700)"
ap soft '{"name":"soft","replicas":3,"cmd":["sleep","60"],"spread_skew":1,"spread_key":"zone"}'
waitfor '[ "$($C get | grep -o "\"name\":\"soft-[0-9]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 3 ]' && ok "a soft constraint only prefers: all 3 run" || ko "soft: $($C get | head -c 500)"
ap dplain '{"name":"dplain","kind":"daemon","cmd":["sleep","60"]}'
ap dtol '{"name":"dtol","kind":"daemon","cmd":["sleep","60"],"tolerations":["*:NoSchedule"]}'
waitfor '[ "$($C get | grep -o "\"name\":\"dtol-[a-d]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 4 ]' && [ "$($C get | grep -o '"name":"dplain-[a-d]"' | wc -l)" = 3 ] && ! $C get | grep -q '"name":"dplain-d"' && ok "a daemon skips the tainted node; one that tolerates it runs on all 4" || ko "daemons: $($C get | grep -o '"name":"d[a-z]*-[a-d]"' | tr '\n' ' ')"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
