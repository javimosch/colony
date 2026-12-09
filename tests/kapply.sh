#!/bin/sh
# Kubernetes YAML straight into apply/delete (the kubectl -f workflow):
# ConfigMaps, Secrets and workloads applied together, the pod's env gets the
# values, notes are returned; stdin (helm template | colony apply -f -);
# nothing is written when one workload is invalid; delete -f removes all of
# it. Locally and on a server.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
cat > $T/app.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata: {name: app-cfg}
data: {LEVEL: debug}
---
apiVersion: v1
kind: Secret
metadata: {name: app-sec}
stringData: {PASS: hunter2}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 2
  template:
    spec:
      containers:
      - name: web
        image: x
        command: ["sh", "-c", "echo level=$LEVEL pass=$PASS; exec sleep 60"]
        env:
        - {name: LEVEL, valueFrom: {configMapKeyRef: {name: app-cfg, key: LEVEL}}}
        - {name: PASS, valueFrom: {secretKeyRef: {name: app-sec, key: PASS}}}
EOF
cat > $T/bad.yaml <<'EOF'
apiVersion: v1
kind: Secret
metadata: {name: never}
stringData: {K: v}
---
apiVersion: v1
kind: Pod
metadata: {name: Bad_Name_That_Is_Far_Too_Long_For_Colony_Names_To_Accept_At_All}
spec:
  containers:
  - {name: c, image: x}
EOF
run() {
  w=$1
  o=$($C apply -f $T/app.yaml); echo "$o" | grep -q '"applied":\["web"\],"configs":1,"secrets":1,"notes":\[' && ok "$w: apply -f app.yaml applies config, secret and workload, with notes" || ko "$w apply: $o"
  $C get | grep -q '"pod":"web"' && [ "$($C get | grep -o '"pod":"web"' | wc -l)" -eq 2 ] && ok "$w: 2 replicas" || ko "$w replicas: $($C get)"
  ! $C get | grep -q '"namespace":"x"' && ok "$w: no namespace invented" || ko "$w ns"
  $C delete -f $T/app.yaml | grep -q '"deleted":\["web"\],"configs":1,"secrets":1' && ! $C get | grep -q '"pod":"web"' && ok "$w: delete -f removes it all" || ko "$w delete: $($C get)"
  ! $C secret list | grep -q app-sec-pass && ! $C config list | grep -q app-cfg-level && ok "$w: its config and secret are gone" || ko "$w kv left"
  o=$(cat $T/app.yaml | $C apply -f - ) && echo "$o" | grep -q '"applied":\["web"\]' && ok "$w: stdin (helm template | colony apply -f -)" || ko "$w stdin: $o"
  $C apply -f $T/bad.yaml >/dev/null 2>&1; rc=$?; [ $rc -ne 0 ] && ! $C secret list | grep -q never && ok "$w: an invalid workload stops everything (exit $rc, no secret written)" || ko "$w atomic"
}
run local
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=ka-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
run server
waitfor 'grep -q "level=debug pass=hunter2" $T/n1/logs/web-0.log 2>/dev/null' && ok "the pod sees the ConfigMap and Secret values" || ko "env: $(cat $T/n1/logs/web-0.log 2>&1)"
$C delete -f $T/app.yaml >/dev/null; waitfor '! $C get | grep -q web-0'
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
