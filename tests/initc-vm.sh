#!/bin/sh
# initContainers with their own image, and exec probes run inside the guest,
# in an image VM: an alpine app whose
# initContainer runs busybox's image (chrooted in the guest), writes into a
# shared emptyDir and the claim volume, as runAsUser. Needs KVM,
# spore, a kernel and Docker Hub (skips otherwise); about 1 minute. Applied
# with colony apply --kernel (the conversion the Kubernetes API uses).
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
K=${COLONY_SPIKE_KERNEL:-$HOME/.cache/colony-spike/x/boot/vmlinuz-6.8.0-151-generic}
export COLONY_SPORE=${COLONY_SPORE:-$HOME/ai/spore/build/spore}
if [ ! -r "$K" ] || [ ! -x "$COLONY_SPORE" ] || [ ! -w /dev/kvm ] || ! curl -s -m 5 -o /dev/null https://registry-1.docker.io/v2/; then echo "skipped: no kernel/spore/kvm/Docker Hub"; echo PASS; exit 0; fi
rm -rf -- /tmp/colony-tests/initc-vm; mkdir -p /tmp/colony-tests/initc-vm; T=/tmp/colony-tests/initc-vm; unset COLONY_SERVER
PIDS=""
# the node leaves its VMs running when killed: stop them by their run path
trap 'kill $PIDS 2>/dev/null; for v in $(pgrep -f "$T/n1/run/"); do kill $v; done; for v in $(pgrep -f "/tmp/colony-tests/initc-vm/"); do kill $v 2>/dev/null; done; sleep 0.5; rm -rf -- /tmp/colony-tests/initc-vm' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { n=$2; i=0; while [ $i -lt $n ]; do eval "$1" && return 0; sleep 1; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=ic-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_VM_KERNEL=$K COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null" 15
COLONY_HOME=$T/n1 $C node --name n1 --interval 200 --api-port $((PORT+1)) 2>$T/node.err & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready' 15
cat > $T/s.yaml <<'Y'
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: app
spec:
  selector:
    matchLabels:
      app: app
  template:
    metadata:
      labels:
        app: app
    spec:
      securityContext:
        runAsUser: 1000
        fsGroup: 1000
      initContainers:
        - name: prep
          image: busybox:1.36
          command: ["sh", "-c", "echo from-busybox > /work/msg; id -u > /work/uid; (cat /etc/alpine-release 2>/dev/null || echo not-alpine) > /work/root; date +%s >> /data/boots; echo x >> /work/count"]
          volumeMounts:
            - name: work
              mountPath: /work
            - name: data
              mountPath: /data
      containers:
        - name: app
          image: alpine:3.20
          command: ["sh", "-c", "echo msg=$(cat /work/msg) uid=$(cat /work/uid) initroot=$(cat /work/root) approot=$(cat /etc/alpine-release) boots=$(wc -l < /data/boots) workdev=$(df /work | tail -1 | cut -d' ' -f1) workcount=$(wc -l < /work/count) rootdev=$(df / | tail -1 | cut -d' ' -f1); exec sleep 3600"]
          volumeMounts:
            - name: work
              mountPath: /work
            - name: data
              mountPath: /data
      volumes:
        - name: work
          emptyDir: {}
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        resources:
          requests:
            storage: 64Mi
Y
o=$($C apply -f $T/s.yaml --kernel $K 2>&1); echo "$o" | grep -q '"ok":true' || ko "apply: $o"
L=$T/n1/logs/app-0.log
waitfor 'grep -q "^msg=" $L 2>/dev/null' 180
grep -q "^msg=from-busybox uid=1000 initroot=not-alpine approot=3.20" $L && ok "busybox initContainer ran in its own root, as runAsUser, before the alpine app; shared emptyDir" || ko "init: $(grep -av '^\[ ' $L | tail -5)"
grep -aq "^msg=.* boots=1 workdev=/dev/vd[a-d] workcount=1" $L && ok "initContainer wrote to the claim volume; the emptyDir is on a disk, not RAM" || ko "volume: $(grep '^msg=' $L)"
grep -aq "^msg=.*rootdev=/dev/vd[a-d]" $L && ok "the image root is a disk, not guest RAM" || ko "volume: $(grep '^msg=' $L)"
# a crash: kill the VM; colony restarts the pod, init and all
for v in $(pgrep -f "spore/build/spore .*$T/n1/run/app-0"); do kill -9 $v; done
waitfor '[ "$(grep -ac "^msg=" $L)" -ge 2 ]' 120 && grep -a "^msg=" $L | tail -1 | grep -aq "boots=2 workdev=/dev/vd[a-d] workcount=1" && ok "after a restart the init runs again, the volume kept its data, the emptyDir started empty" || ko "restart: $(grep '^msg=' $L)"
cat > $T/p.yaml <<'Y'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: probed
spec:
  selector:
    matchLabels:
      app: probed
  template:
    metadata:
      labels:
        app: probed
    spec:
      containers:
        - name: app
          image: alpine:3.20
          env:
            - name: FLAG
              value: /tmp/alive
          command: ["sh", "-c", "echo x >> /rootfile; echo started rootfile=$(wc -l < /rootfile) rootdev=$(df / | tail -1 | cut -d' ' -f1); touch /tmp/alive; sleep 25; echo hung; rm /tmp/alive; exec sleep 3600"]
          readinessProbe:
            exec:
              command: ["sh", "-c", "test -f $FLAG"]
          livenessProbe:
            periodSeconds: 2
            exec:
              command: ["sh", "-c", "test -f $FLAG"]
Y
o=$($C apply -f $T/p.yaml --kernel $K 2>&1); echo "$o" | grep -q '"ok":true' || ko "apply probed: $o"
P=$T/n1/logs/probed-0.log; [ -f $P ] || P=$(ls $T/n1/logs/probed*.log 2>/dev/null | head -1)
waitfor '$C get 2>/dev/null | grep -q "\"probed-0\"[^}]*\"ready\":true"' 120 && ok "exec readiness probe runs in the guest, with the container's env" || ko "ready: $($C get | head -c 600) $(tail -5 $T/node.err) $(tail -3 $T/n1/logs/probed*.log)"
waitfor '[ "$(cat $T/n1/logs/probed*.log 2>/dev/null | grep -ac "^started")" -ge 2 ]' 90 && ok "exec liveness probe fails inside the guest once the app stops answering: restarted"
[ "$(grep -a "^started" $T/n1/logs/probed*.log | tr -d '\r' | sort -u)" = "started rootfile=1 rootdev=/dev/vda" ] && ok "the root is a disk, and what the app wrote to it is gone after a restart (a fresh copy per start)" || ko "root: $(grep -a '^started' $T/n1/logs/probed*.log)" || ko "liveness: $(grep -ah 'started\|hung\|probe' $T/n1/logs/probed*.log | tail -5)"
$C delete probed >/dev/null 2>&1
$C delete app >/dev/null 2>&1; waitfor '! pgrep -f "$T/n1/run/" >/dev/null' 30 && ok "delete stops the VMs" || ko "VMs left: $(pgrep -fa "$T/n1/run/" | cut -c1-120)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
