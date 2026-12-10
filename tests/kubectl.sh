#!/bin/sh
# Real kubectl against colony over https (skipped when kubectl is not on
# PATH): apply a ConfigMap + Deployment, get, label, scale, edit
# (non-interactive editor), patch, apply again (three-way), replace, delete.
set -u
command -v kubectl >/dev/null || { echo "skip: no kubectl"; echo PASS; exit 0; }
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=kc-$$
openssl req -x509 -newkey rsa:2048 -nodes -keyout $T/k.pem -out $T/c.pem -days 1 -subj /CN=localhost -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
COLONY_HOME=$T/s $C serve --port $PORT --tls-cert $T/c.pem --tls-key $T/k.pem 2>/dev/null & PIDS="$PIDS $!"
export COLONY_SERVER=https://127.0.0.1:$PORT SSL_CERT_FILE=$T/c.pem
waitfor "curl -s -m 1 --cacert $T/c.pem $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
$C kubeconfig --ca $T/c.pem > $T/kc 2>/dev/null; export KUBECONFIG=$T/kc
n() { $C get | grep -o '"pod":"web"' | wc -l; }
cat > $T/app.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata: {name: cfg}
data: {LEVEL: debug}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 2
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers:
      - name: web
        image: x
        command: ["sh", "-c", "echo level=$LEVEL; exec sleep 60"]
        env:
        - {name: LEVEL, valueFrom: {configMapKeyRef: {name: cfg, key: LEVEL}}}
EOF
o=$(kubectl apply -f $T/app.yaml 2>&1); echo "$o" | grep -q "deployment.apps/web created" && echo "$o" | grep -q "configmap/cfg created" && ok "kubectl apply -f: created" || ko "apply: $o"
waitfor '[ "$(n)" -eq 2 ]' && waitfor 'grep -q level=debug $T/n1/logs/web-0.log 2>/dev/null' && ok "2 replicas run with the ConfigMap value" || ko "run: $($C get)"
kubectl get deploy web 2>&1 | grep -q "^web" && kubectl get cm cfg 2>&1 | grep -q "^cfg" && ok "kubectl get deploy / cm" || ko "get: $(kubectl get deploy web 2>&1)"
kubectl label deploy web tier=front >/dev/null 2>&1 && [ "$(kubectl get deploy web -o jsonpath='{.metadata.labels.tier}')" = front ] && ok "kubectl label" || ko "label: $(kubectl label deploy web tier=front 2>&1)"
kubectl scale deploy web --replicas=3 >/dev/null 2>&1 && waitfor '[ "$(n)" -eq 3 ]' && ok "kubectl scale --replicas=3" || ko "scale: $(kubectl scale deploy web --replicas=3 2>&1) n=$(n)"
KUBE_EDITOR="sed -i s/replicas:\ 3/replicas:\ 1/" kubectl edit deploy web >/dev/null 2>&1 && waitfor '[ "$(n)" -eq 1 ]' && ok "kubectl edit (replicas 3 -> 1)" || ko "edit: $(KUBE_EDITOR='sed -i s/replicas:\ 3/replicas:\ 1/' kubectl edit deploy web 2>&1) n=$(n)"
kubectl patch deploy web --type=json -p '[{"op":"replace","path":"/spec/replicas","value":2}]' >/dev/null 2>&1 && waitfor '[ "$(n)" -eq 2 ]' && ok "kubectl patch --type=json" || ko "patch json: $(kubectl patch deploy web --type=json -p '[{"op":"replace","path":"/spec/replicas","value":2}]' 2>&1)"
sed -i 's/replicas: 2/replicas: 1/' $T/app.yaml
o=$(kubectl apply -f $T/app.yaml 2>&1); echo "$o" | grep -q "deployment.apps/web configured" && waitfor '[ "$(n)" -eq 1 ]' && ok "kubectl apply again: configured, 1 replica" || ko "reapply: $o n=$(n)"
o=$(kubectl apply --server-side --force-conflicts -f $T/app.yaml 2>&1); echo "$o" | grep -q "serverside-applied" && ok "kubectl apply --server-side" || ko "ssa: $o"
kubectl get deploy web -o yaml > $T/web.yaml 2>/dev/null && sed -i 's/replicas: 1/replicas: 2/' $T/web.yaml && kubectl replace -f $T/web.yaml >/dev/null 2>&1 && waitfor '[ "$(n)" -eq 2 ]' && ok "kubectl get -o yaml | replace" || ko "replace: $(kubectl replace -f $T/web.yaml 2>&1)"
# the daily commands
kubectl logs deploy/web --tail=1 2>&1 | grep -q "level=debug" && ok "kubectl logs deploy/web" || ko "logs: $(kubectl logs deploy/web --tail=1 2>&1)"
timeout 3 kubectl logs -f web-0 > $T/lf.out 2>&1; grep -q "level=debug" $T/lf.out && ok "kubectl logs -f (stream held until stopped)" || ko "logs -f: $(cat $T/lf.out)"
timeout 4 kubectl get pods -w > $T/w.out 2>&1 & W=$!; sleep 1.5; kubectl scale deploy web --replicas=3 >/dev/null 2>&1; wait $W
grep -q "web-2" $T/w.out && ok "kubectl get pods -w shows a new pod" || ko "watch: $(cat $T/w.out)"
kubectl get events 2>&1 | grep -q "Scheduled" && ok "kubectl get events" || ko "events: $(kubectl get events 2>&1 | head -3)"
kubectl describe pod web-0 2>&1 | grep -q "Scheduled" && ok "kubectl describe pod (with events)" || ko "describe: $(kubectl describe pod web-0 2>&1 | tail -5)"
timeout 20 kubectl rollout status deploy/web --timeout=15s 2>&1 | grep -q "successfully rolled out" && ok "kubectl rollout status" || ko "rollout status: $(timeout 20 kubectl rollout status deploy/web --timeout=15s 2>&1)"
kubectl get deploy web 2>&1 | grep -q "^web *3/3" && ok "kubectl get deploy: READY 3/3" || ko "get deploy: $(kubectl get deploy web 2>&1)"
kubectl set image deploy/web web=x2 >/dev/null 2>&1 || kubectl patch deploy web -p '{"spec":{"template":{"spec":{"containers":[{"name":"web","image":"x2"}]}}}}' >/dev/null 2>&1
kubectl rollout history deploy/web 2>&1 | grep -c "^[0-9]" | grep -q "^[2-9]" && ok "kubectl rollout history lists revisions" || ko "history: $(kubectl rollout history deploy/web 2>&1)"
o=$(kubectl rollout undo deploy/web 2>&1); echo "$o" | grep -q "rolled back" && [ "$(kubectl get deploy web -o jsonpath='{.spec.template.spec.containers[0].image}')" = x ] && ok "kubectl rollout undo" || ko "undo: $o image=$(kubectl get deploy web -o jsonpath='{.spec.template.spec.containers[0].image}')"
timeout 25 kubectl rollout status deploy/web --timeout=20s >/dev/null 2>&1
o=$(kubectl exec web-0 -- sh -c 'echo in $(hostname); exit 4' 2>&1); rc=$?; [ "$rc" = 4 ] && echo "$o" | grep -q "in web-0" && ok "kubectl exec: output and exit code 4" || ko "exec: rc=$rc $o"
[ "$(echo piped | kubectl exec -i web-0 -- cat 2>&1)" = piped ] && ok "kubectl exec -i (stdin)" || ko "exec -i: $(echo piped | kubectl exec -i web-0 -- cat 2>&1)"
# exec -it needs a terminal on kubectl's side: script(1) gives it one
o=$(script -qec "kubectl exec -it web-0 -- sh -c 'tty; exit 6'" /dev/null </dev/null 2>&1); rc=$?
echo "$o" | grep -q "^/dev/pts/" && [ "$rc" = 6 ] && ok "kubectl exec -it: a pty in the pod, exit code 6" || ko "exec -it: rc=$rc $o"
# kubectl cp is tar over exec, both ways
# --no-preserve: without it, copying in fails for a client whose uid is not 1000
head -c 50000 /dev/urandom > $T/blob; mkdir -p $T/dir/sub; echo deep > $T/dir/sub/f
kubectl cp --no-preserve=true $T/blob web-0:/tmp/blob >/dev/null 2>&1 && kubectl cp web-0:/tmp/blob $T/blob.back >/dev/null 2>&1 && cmp -s $T/blob $T/blob.back && ok "kubectl cp to the pod and back: 50 kB identical" || ko "cp: $(kubectl cp --no-preserve=true $T/blob web-0:/tmp/blob 2>&1)"
kubectl cp --no-preserve=true $T/dir web-0:/tmp/dir >/dev/null 2>&1 && [ "$(kubectl exec web-0 -- cat /tmp/dir/sub/f 2>&1)" = deep ] && ok "kubectl cp a directory" || ko "cp dir: $(kubectl exec web-0 -- ls -R /tmp/dir 2>&1)"
LP=$("$(dirname "$0")/freeport")
kubectl exec web-0 -- sh -c 'cd /tmp && echo via-port-forward > pf.html && (setsid python3 -m http.server 7070 --bind 127.0.0.1 >/dev/null 2>&1 &)' >/dev/null 2>&1
kubectl port-forward pod/web-0 $LP:7070 > $T/pf.out 2>&1 & PF=$!
i=0; while [ $i -lt 40 ] && ! curl -s -m 2 http://127.0.0.1:$LP/pf.html 2>/dev/null | grep -q via-port-forward; do sleep 0.3; i=$((i+1)); done
curl -s -m 3 http://127.0.0.1:$LP/pf.html | grep -q via-port-forward && curl -s -m 3 http://127.0.0.1:$LP/pf.html | grep -q via-port-forward && ok "kubectl port-forward (two requests)" || ko "port-forward: $(cat $T/pf.out; kubectl get pods 2>&1)"
kill $PF 2>/dev/null
o=$(kubectl delete -f $T/app.yaml 2>&1); echo "$o" | grep -q 'deployment.apps "web" deleted' && waitfor '[ "$(n)" -eq 0 ]' && ok "kubectl delete -f: pods gone" || ko "delete: $o"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
