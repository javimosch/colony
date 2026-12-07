#!/bin/sh
# Time from `apply` to N pods Running. Run on rbm4 (never on the dev laptop).
set -eu
N=${1:-50}
export COLONY_HOME=$(mktemp -d); trap 'rm -rf "$COLONY_HOME"' EXIT
C=$(dirname "$0")/build/colony
printf '{"name":"b","cmd":["sleep","600"],"replicas":%s,"restart":"always"}' "$N" > "$COLONY_HOME/b.json"
t0=$(date +%s%N)
$C apply -f "$COLONY_HOME/b.json" >/dev/null
$C agent --once >/dev/null
until [ "$($C get | grep -o '"Running"' | wc -l)" -ge "$N" ]; do :; done
t1=$(date +%s%N)
echo "{\"pods\":$N,\"ms_to_running\":$(( (t1-t0)/1000000 ))}"
$C delete b >/dev/null; $C agent --once >/dev/null
