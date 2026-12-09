#!/bin/sh
# kind daemon: one instance per Ready, uncordoned node matching node_selector
# (pod-<node>), a node-local volume each; a joining node gets one, a cordoned
# node loses it. convert maps DaemonSet and StatefulSet.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
waitfor() { i=0; while [ $i -lt 60 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
running() { $C get | grep -o "\"name\":\"$1[^}]*\"state\":\"Running\"" | wc -l; }
# local mode: one instance
export COLONY_HOME=$T/l; unset COLONY_SERVER
printf '{"name":"agent","kind":"daemon","cmd":["sleep","60"]}' > $T/a.json; $C apply -f $T/a.json >/dev/null
$C agent --interval 50 2>/dev/null & AG=$!
waitfor 'st agent-local | grep -q Running' && ok "local: one instance, agent-local" || ko "local: $($C get)"
kill $AG
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=d-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/n1 $C node --name n1 --label role=edge --interval 100 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/n2 $C node --name n2 --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 2 ]'
printf '{"name":"agent","kind":"daemon","volumes":["cache:/c"],"cmd":["sh","-c","touch /c/here; exec sleep 60"]}' > $T/a.json
printf '{"name":"edge","kind":"daemon","node_selector":["role=edge"],"cmd":["sleep","60"]}' > $T/e.json
$C apply -f $T/a.json >/dev/null; $C apply -f $T/e.json >/dev/null
waitfor '[ "$(running agent-)" -eq 2 ]' && st agent-n1 | grep -q '"node":"n1"' && st agent-n2 | grep -q '"node":"n2"' && ok "one instance per node, each on its own node" || ko "placement: $($C get)"
waitfor '[ -f $T/n1/volumes/cache-agent-n1/here ] && [ -f $T/n2/volumes/cache-agent-n2/here ]' && ok "a node-local volume per instance" || ko "volumes"
waitfor '[ "$(running edge-)" -eq 1 ]' && st edge-n1 | grep -q Running && [ -z "$(st edge-n2)" ] && ok "node_selector: only the matching node" || ko "selector: $($C get)"
COLONY_HOME=$T/n3 $C node --name n3 --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor 'st agent-n3 | grep -q "\"node\":\"n3\"[^}]*Running\|Running[^}]*\"node\":\"n3\""' || waitfor 'st agent-n3 | grep -q Running'
waitfor 'st agent-n3 | grep -q Running' && ok "a joining node gets an instance" || ko "join: $(st agent-n3)"
$C cordon n2 >/dev/null 2>&1 || curl -s -X POST -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER/v1/nodes/n2/cordon >/dev/null
waitfor '[ -z "$(st agent-n2)" ]' && ok "a cordoned node loses its instance" || ko "cordon: $(st agent-n2)"
$C rollout agent 2>/dev/null | grep -q '"desired":2' && ok "rollout desired counts daemon instances" || ko "rollout: $($C rollout agent 2>&1)"
cat > $T/k.yaml <<'Y'
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: logs}
spec:
  template:
    spec:
      containers:
      - {name: l, image: x, command: ["shipper"]}
---
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: pg}
spec:
  replicas: 3
  template:
    spec:
      containers:
      - name: pg
        image: x
        command: ["pg"]
        volumeMounts: [{name: data, mountPath: /var/lib/pg}]
  volumeClaimTemplates:
  - metadata: {name: data}
Y
o=$(COLONY_HOME=$T/c $C convert -f $T/k.yaml 2>&1)
echo "$o" | grep -q '"kind":"daemon"' && echo "$o" | grep -q '"kind":"stateful"' && echo "$o" | grep -q '"volumes":\["data:/' && ! echo "$o" | grep -q "shared by all replicas" && ok "convert: DaemonSet -> daemon, StatefulSet -> stateful with data-pg-N volumes" || ko "convert: $o"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
