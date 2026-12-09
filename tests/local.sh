#!/bin/sh
# M0 local mode: apply, restart with backoff, restart=never, delete.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; "$REAP" "$COLONY_HOME"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
printf '{"name":"crash","cmd":["sh","-c","exit 1 # colony-ltest-%s"]}' $$ > $COLONY_HOME/c.json
printf '{"name":"once","cmd":["true"],"restart":"never"}' > $COLONY_HOME/o.json
printf '{"name":"up","cmd":["sh","-c","exec sleep 300 # colony-ltest-%s"],"replicas":3}' $$ > $COLONY_HOME/u.json
for f in c o u; do $C apply -f $COLONY_HOME/$f.json >/dev/null; done
$C agent --interval 50 2>/dev/null & AG=$!
# wait for the state rather than a fixed time (the parallel suite run is loaded)
i=0; while [ $i -lt 40 ]; do g=$($C get)
  [ "$(echo "$g" | grep -o '"pod":"up","node":"local","state":"Running"' | wc -l)" -eq 3 ] && [ "$(echo "$g" | grep -o '"name":"crash-0"[^}]*' | grep -o '"restarts":[0-9]*' | cut -d: -f2)" -ge 3 ] 2>/dev/null && break
  sleep 0.2; i=$((i+1)); done
[ "$(echo "$g" | grep -o '"pod":"up","node":"local","state":"Running"' | wc -l)" -eq 3 ] && ok "3 up Running" || ko "3 up Running: $g"
r=$(echo "$g" | grep -o '"name":"crash-0"[^}]*' | grep -o '"restarts":[0-9]*' | cut -d: -f2)
[ "${r:-0}" -ge 3 ] && [ "${r:-0}" -le 6 ] && ok "crash restarts with backoff ($r)" || ko "crash backoff ($r)"
echo "$g" | grep -q '"name":"once-0"[^}]*"restarts":0' && ok "restart=never not restarted" || ko "restart=never"
$C delete up >/dev/null; sleep 0.5
[ -z "$(ls $COLONY_HOME/run/up-* 2>/dev/null)" ] && ok "delete stops instances" || ko "delete"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
