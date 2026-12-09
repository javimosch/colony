#!/bin/sh
# Scheduling: taints and tolerations (NoSchedule keeps pods off, NoExecute
# evicts), anti_affinity spreads replicas or keeps pods apart, affinity puts a
# pod beside another, topology by label, prefer, priority order.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
nodeof() { st $1 | grep -o '"node":"[a-z0-9-]*"' | cut -d'"' -f4; }
waitfor() { i=0; while [ $i -lt 60 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=t-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/a $C node --name a --label zone=eu --label disk=ssd --interval 100 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/b $C node --name b --label zone=eu --interval 100 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/g $C node --name g --label zone=us --taint gpu=true:NoSchedule --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '[ "$($C nodes | grep -o Ready | wc -l)" -eq 3 ]'
$C nodes | grep -q '"taints":\["gpu=true:NoSchedule"\]' && ok "nodes show taints" || ko "taints: $($C nodes)"
ap() { printf '%s' "$2" > $T/$1.json; $C apply -f $T/$1.json >/dev/null || ko "apply $1"; }
ap plain '{"name":"plain","replicas":4,"cmd":["sleep","60"]}'
ap train '{"name":"train","cmd":["sleep","60"],"node_selector":["zone=us"],"tolerations":["gpu=true:NoSchedule"]}'
waitfor '[ "$($C get | grep -o "\"name\":\"plain-[0-9]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 4 ]'
[ -z "$($C get | grep -o '"name":"plain-[0-9]"[^}]*"node":"g"')" ] && ok "NoSchedule taint keeps untolerating pods off g" || ko "taint: $($C get)"
waitfor 'st train-0 | grep -q Running' && [ "$(nodeof train-0)" = g ] && ok "a pod that tolerates the taint runs on g" || ko "toleration: $(st train-0)"
ap web '{"name":"web","replicas":3,"cmd":["sleep","60"],"anti_affinity":["web"]}'
waitfor '[ "$($C get | grep -o "\"name\":\"web-[0-9]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 2 ]'; sleep 0.5
[ "$(nodeof web-0)" != "$(nodeof web-1)" ] && st web-2 | grep -q '"state":"Pending".*anti_affinity: web already runs' && ok "anti_affinity on itself: one replica per node, the third Pending (g is tainted)" || ko "anti: $($C get | grep -o '"name":"web-[^}]*')"
ap zz '{"name":"zz","replicas":2,"cmd":["sleep","60"],"anti_affinity":["zz"],"topology":"zone","tolerations":["*"]}'
waitfor '[ "$($C get | grep -o "\"name\":\"zz-[0-9]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 2 ]' && { [ "$(nodeof zz-0)" = g ] || [ "$(nodeof zz-1)" = g ]; } && ok "topology zone: one replica in eu, one in us" || ko "zone spread: $($C get | grep -o '"name":"zz-[^}]*')"
ap side '{"name":"side","cmd":["sleep","60"],"affinity":["train"],"tolerations":["gpu:NoSchedule"]}'
waitfor 'st side-0 | grep -q Running' && [ "$(nodeof side-0)" = g ] && ok "affinity: placed beside train on g" || ko "affinity: $(st side-0)"
ap fast '{"name":"fast","cmd":["sleep","60"],"prefer":["disk=ssd"]}'
waitfor 'st fast-0 | grep -q Running' && [ "$(nodeof fast-0)" = a ] && ok "prefer disk=ssd: placed on a" || ko "prefer: $(st fast-0)"
# NoExecute: restart b with a taint; its untolerating instances move away
for p in $PIDS; do :; done
BP=$(echo $PIDS | cut -d' ' -f3); kill $BP; sleep 0.3
COLONY_HOME=$T/b $C node --name b --label zone=eu --taint maint=yes:NoExecute --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '[ -z "$($C get | grep -o "\"name\":\"plain-[0-9]\"[^}]*\"node\":\"b\"")" ] && [ "$($C get | grep -o "\"name\":\"plain-[0-9]\"[^}]*\"state\":\"Running\"" | wc -l)" -eq 4 ]' && $C events 2>/dev/null | grep -q Evicted && ok "NoExecute: instances leave b (Evicted), all 4 run elsewhere" || ko "evict: $($C get | grep -o '"name":"plain-[^}]*')"
# priority: both want all of a's cpu; placed in one pass, the higher wins
CAP=$($C nodes | grep -o '"name":"a"[^}]*' | grep -o '"cpu_capacity":[0-9]*' | cut -d: -f2)
$C node cordon a >/dev/null 2>&1 || curl -s -X POST -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER/v1/nodes/a/cordon >/dev/null
waitfor '[ -z "$(st fast-0 | grep "\"node\":\"a\"")" ]'
ap lo "{\"name\":\"lo\",\"cmd\":[\"sleep\",\"60\"],\"node_selector\":[\"disk=ssd\"],\"cpu\":\"${CAP}m\",\"priority\":0}"
ap hi "{\"name\":\"top\",\"cmd\":[\"sleep\",\"60\"],\"node_selector\":[\"disk=ssd\"],\"cpu\":\"${CAP}m\",\"priority\":10}"
sleep 0.3
curl -s -X POST -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER/v1/nodes/a/uncordon >/dev/null
waitfor 'st top-0 | grep -q Running' && st lo-0 | grep -q '"state":"Pending"' && ok "priority: top (priority 10, sorts after lo) placed first on the one slot, lo Pending" || ko "priority: $(st top-0) / $(st lo-0)"
for bad in '"tolerations":["gpu=x:Sometimes"]' '"anti_affinity":["Bad Name"]' '"topology":"zone"' '"prefer":["nolabel"]' '"priority":5000000'; do
  printf '{"name":"x","cmd":["x"],%s}' "$bad" > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] || ko "accepted $bad"; done; ok "bad tolerations, affinity, topology, prefer, priority refused"
cat > $T/k.yaml <<'Y'
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata: {name: high}
value: 1000
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: api}
spec:
  replicas: 3
  template:
    metadata: {labels: {app: api}}
    spec:
      priorityClassName: high
      tolerations:
      - {key: gpu, operator: Equal, value: "true", effect: NoSchedule}
      - {key: maint, operator: Exists}
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
            - matchExpressions: [{key: topology.kubernetes.io/region, operator: In, values: [eu]}]
          preferredDuringSchedulingIgnoredDuringExecution:
          - weight: 1
            preference: {matchExpressions: [{key: disk, operator: In, values: [ssd]}]}
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
          - labelSelector: {matchLabels: {app: api}}
            topologyKey: topology.kubernetes.io/zone
      containers:
      - {name: a, image: x, command: ["api"]}
Y
o=$($C convert -f $T/k.yaml 2>&1)
echo "$o" | grep -q '"tolerations":\["gpu=true:NoSchedule","maint"\]' && echo "$o" | grep -q '"prefer":\["disk=ssd"\]' && echo "$o" | grep -q '"anti_affinity":\["api"\],"topology":"topology.kubernetes.io/zone"' && echo "$o" | grep -q '"priority":1000' && echo "$o" | grep -q '"node_selector":\["topology.kubernetes.io/region=eu"\]' && ok "convert: tolerations, node affinity, self anti-affinity, PriorityClass" || ko "convert: $o"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
