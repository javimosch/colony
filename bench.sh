#!/bin/sh
# bench.sh N: time from `apply` to N pods Running, on a throwaway machine (never a
# shared box). Cluster mode: serve + one node on this machine, 1 s heartbeats.
# Prints JSON. Scratch state stays under /tmp/colony-bench (literal, removed at the end).
set -eu
N=${1:-50}
C=${COLONY_BIN:-$(dirname "$0")/build/colony}
mkdir -p /tmp/colony-bench
export COLONY_HOME=/tmp/colony-bench/s COLONY_TOKEN=bench COLONY_SERVER=http://127.0.0.1:7470
$C serve >/dev/null 2>&1 & S=$!
COLONY_HOME=/tmp/colony-bench/n $C node --name n1 --api-port 0 >/dev/null 2>&1 & A=$!
sleep 1.5
printf '{"name":"b","cmd":["sleep","600"],"replicas":%s}' "$N" > /tmp/colony-bench/b.json
t0=$(date +%s%N)
$C apply -f /tmp/colony-bench/b.json >/dev/null
until [ "$($C get | grep -o '"state":"Running"' | wc -l)" -ge "$N" ]; do sleep 0.02; done
t1=$(date +%s%N)
rs=$(ps -o rss= -p $S | tr -d ' '); ra=$(ps -o rss= -p $A | tr -d ' ')
echo "{\"pods\":$N,\"ms_to_running\":$(( (t1-t0)/1000000 )),\"server_rss_kb\":$rs,\"node_rss_kb\":$ra}"
$C delete b >/dev/null; sleep 2
kill $A $S; sleep 0.5
rm -rf /tmp/colony-bench
