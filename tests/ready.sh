#!/bin/sh
# M11: readiness gates service routing and rolling updates.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX)
export COLONY_HOME=$T; unset COLONY_SERVER
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "colony-rdtest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 40 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
nready() { $C get | grep -o '"ready":true' | wc -l; }
pod() { printf '{"name":"r","cmd":["sh","-c","exec sleep 300 # colony-rdtest-%s %s"],"replicas":2,"probe_every_ms":100,"ready":["sh","-c","test -f %s/ok-%s"]}' $$ $1 $T $1 > $T/r.json; $C apply -f $T/r.json >/dev/null; }
pod v1
$C agent --interval 100 2>/dev/null & AG=$!
waitfor '[ "$($C get | grep -o "\"state\":\"Running\"" | wc -l)" -eq 2 ]'
sleep 0.5; [ "$(nready)" -eq 0 ] && ok "Running but not ready while the check fails" || ko "ready early: $($C get)"
touch $T/ok-v1
waitfor '[ "$(nready)" -eq 2 ]' && ok "ready once the check passes" || ko "never ready"
pod v2; sleep 1.5
n2=$(pgrep -f "colony-rdtest-$$ v2" | wc -l); n1=$(pgrep -f "colony-rdtest-$$ v1" | wc -l)
[ "$n1" -ge 1 ] && ok "rollout holds while the new instance is not ready (v1=$n1 v2=$n2)" || ko "rollout ran ahead: v1=$n1 v2=$n2"
touch $T/ok-v2
waitfor '[ "$(pgrep -f "colony-rdtest-$$ v1" | wc -l)" -eq 0 ] && [ "$(nready)" -eq 2 ]' && ok "rollout completes once ready" || ko "rollout stuck"
printf '{"name":"j","kind":"job","cmd":["true"],"ready":["true"]}' > $T/j.json; $C apply -f $T/j.json >/dev/null 2>&1; [ $? = 85 ] && ok "ready on a job refused" || ko "job ready"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
