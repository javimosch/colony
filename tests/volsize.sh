#!/bin/sh
# Per-volume size limits (volume_sizes, like a PVC's storage request): an
# instance that fills its volume past the limit is stopped with VolumeFull and
# not restarted while the volume is over; raising the limit (or freeing space)
# lets it start again; bad specs are refused; convert maps PVC storage.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
AG=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap '$C delete fill >/dev/null 2>&1; sleep 0.4; kill $AG 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
# writes 1 MiB every 0.1 s into /data
spec() { printf '{"name":"fill","volumes":["data:/data"],"volume_sizes":["data=%s"],"cmd":["sh","-c","i=0; while :; do head -c 1048576 /dev/zero > /data/f$i; i=$((i+1)); sleep 0.1; done"]}' "$1" > $T/f.json; $C apply -f $T/f.json; }
spec 5M >/dev/null || ko "apply"
$C agent --interval 100 2>/dev/null & AG=$!
waitfor 'st fill-0 | grep -q "VolumeFull: data uses [0-9]*M > its size 5M"' && ok "filled past 5M: stopped with VolumeFull" || ko "full: $(st fill-0)"
used=$(du -sm $T/l/volumes/data | cut -f1); [ "$used" -le 20 ] && ok "stopped near the limit (${used}M of 5M; checked every 1 s, writer at 10 MB/s)" || ko "used ${used}M"
sleep 1.5; st fill-0 | grep -q '"state":"Exited","pid":[0-9]*,"restarts":0' && st fill-0 | grep -q VolumeFull && ok "not restarted while the volume is over" || ko "restarted: $(st fill-0)"
spec 64M >/dev/null
waitfor 'st fill-0 | grep -q "\"state\":\"Running\""' && ok "raising the limit lets it start again" || ko "raise: $(st fill-0)"
for bad in '"volume_sizes":["nope=1G"]' '"volume_sizes":["data"]' '"volume_sizes":["data=lots"]'; do
  printf '{"name":"x","volumes":["data:/data"],"cmd":["x"],%s}' "$bad" > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] || ko "accepted $bad"; done; ok "bad volume_sizes refused"
cat > $T/pvc.yaml <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: db-data}
spec:
  resources: {requests: {storage: 2Gi}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: db}
spec:
  template:
    spec:
      containers:
      - name: db
        image: x
        command: ["run"]
        volumeMounts: [{name: d, mountPath: /data}]
      volumes: [{name: d, persistentVolumeClaim: {claimName: db-data}}]
EOF
$C convert -f $T/pvc.yaml | grep -q '"volume_sizes":\["db-data=2G"\]' && ok "convert: PVC storage becomes volume_sizes" || ko "convert: $($C convert -f $T/pvc.yaml)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
