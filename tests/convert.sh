#!/bin/sh
# colony convert (k3s gap 2): Kubernetes YAML -> colony pods, end to end.
# Converts a ConfigMap + Secret + Deployment + Service + CronJob set with
# --dir, runs the generated apply.sh, and checks the pods really run: the
# config file is mounted where the rewritten argument points, the secret and
# configMapKeyRef env arrive, the Service port answers, the job runs. Also:
# notes for every loss, dotted label keys, bad YAML -> 85, secrets hidden
# unless --with-secrets.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
command -v python3 >/dev/null || { echo "skipped: no python3"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 34000 + $$ % 3000 * 4 )); SP=$("$(dirname "$0")/freeport")
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "colony-cvtest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
cat > $T/app.yaml <<YAML
apiVersion: v1
kind: ConfigMap
metadata: {name: web-conf}
data:
  app.conf: |
    greeting = hello from a configmap
  LOG_LEVEL: debug
---
apiVersion: v1
kind: Secret
metadata:
  name: db
data:
  password: czNjcjN0   # base64 of s3cr3t
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  labels: {app.kubernetes.io/name: web}
spec:
  replicas: 2
  template:
    metadata:
      labels:
        app.kubernetes.io/name: web
    spec:
      containers:
      - name: web
        image: example/web:1
        command: ["sh", "-c"]
        args:
          - |
            cat /etc/web/app.conf; echo "pw=\$DB_PASSWORD level=\$LEVEL"
            exec python3 -m http.server \$PORT --bind 127.0.0.1 # colony-cvtest-$$
        env:
        - name: DB_PASSWORD
          valueFrom: {secretKeyRef: {name: db, key: password}}
        - name: LEVEL
          valueFrom:
            configMapKeyRef: {name: web-conf, key: LOG_LEVEL}
        readinessProbe:
          httpGet: {path: /, port: 8080}
        volumeMounts:
        - name: conf
          mountPath: /etc/web
          readOnly: true
      - name: sidecar
        image: busybox
      volumes:
      - name: conf
        configMap: {name: web-conf}
---
apiVersion: v1
kind: Service
metadata: {name: web}
spec:
  selector:
    app.kubernetes.io/name: web
  ports: [{port: $SP, targetPort: 8080}]
---
apiVersion: batch/v1
kind: CronJob
metadata: {name: tick}
spec:
  schedule: "*/5 * * * *"
  jobTemplate:
    spec:
      template:
        spec:
          containers:
          - name: t
            command: [sh, -c, "echo tick-ran"]
---
kind: Ingress
metadata: {name: web}
YAML
$C convert -f $T/app.yaml > $T/out.json; out=$(cat $T/out.json)
p() { python3 -c "import json,sys; d=json.load(open('$T/out.json')); print($1)"; }
[ "$(p "len(d['pods'])")" = 2 ] && ok "two workloads converted" || ko "pods: $out"
[ "$(p "d['pods'][0]['expose']")" = $SP ] && ok "Service matched by a dotted label key" || ko "expose"
[ "$(p "d['pods'][1]['schedule']")" = '*/5 * * * *' ] && ok "CronJob */5 keeps its cron schedule" || ko "schedule"
p "'\n'.join(d['notes'])" | grep -q "sidecar dropped" && p "'\n'.join(d['notes'])" | grep -q "Ingress/web: not converted" && p "'\n'.join(d['notes'])" | grep -q "rewritten to follow the moved mount" && ok "notes: dropped sidecar, Ingress, moved mount" || ko "notes: $(p "d['notes']")"
! grep -q s3cr3t $T/out.json && ok "secret values hidden without --with-secrets" || ko "secret leaked"
printf 'a: [1,\n' | $C convert -f - >/dev/null 2>&1; [ $? = 85 ] && ok "unreadable YAML -> 85" || ko "bad yaml code"
$C convert -f $T/app.yaml --dir $T/out --with-secrets >/dev/null || ko "convert --dir"
[ "$(stat -c %a $T/out/secrets/db-password)" = 600 ] && [ "$(cat $T/out/secrets/db-password)" = s3cr3t ] && ok "--with-secrets writes owner-only secret files" || ko "secret file"
(cd $T && PATH=$(dirname $C):$PATH sh out/apply.sh >/dev/null) && ok "generated apply.sh runs" || ko "apply.sh"
COLONY_CRON_TICK_MS=1000 $C agent --interval 200 2>/dev/null & AG=$!
waitfor '[ "$($C get | grep -o "\"ready\":true" | wc -l)" -ge 2 ]' && ok "both replicas ready (readiness probe converted)" || ko "ready: $($C get)"
grep -q "hello from a configmap" $T/logs/web-0.log && ok "ConfigMap file mounted at the rewritten path" || ko "conf: $(head -3 $T/logs/web-0.log)"
grep -q "pw=s3cr3t level=debug" $T/logs/web-0.log && ok "secretKeyRef and configMapKeyRef env arrive" || ko "env: $(head -3 $T/logs/web-0.log)"
curl -sf -m 2 http://127.0.0.1:$SP/ >/dev/null && ok "Service port answers through colony's proxy" || ko "service"
waitfor 'grep -q tick-ran $T/logs/tick-0.log 2>/dev/null' && ok "CronJob ran on its schedule (a cron minute shortened to 1 s)" || ko "job"
cat > $T/ed.yaml <<'YEOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: app}
spec:
  template:
    spec:
      containers:
      - name: app
        image: x
        command: ["run"]
        volumeMounts:
        - {name: cache, mountPath: /cache}
        - {name: t, mountPath: /tmp}
        - {name: d, mountPath: /etc/app, subPath: conf/app}
        - {name: d, mountPath: /bad, subPath: ../up}
      volumes:
      - {name: cache, emptyDir: {}}
      - {name: t, emptyDir: {}}
      - {name: d, persistentVolumeClaim: {claimName: data}}
YEOF
o=$($C convert -f $T/ed.yaml)
echo "$o" | grep -q '"volumes":\["data/conf/app:/d"\],"scratch":\["/cache"\]' && echo "$o" | grep -q "dropped: subPath ../up" && ok "emptyDir -> scratch, subPath -> NAME/sub, a bad subPath drops the mount" || ko "emptydir/subpath: $o"
cat > $T/ns.yaml <<'YEOF'
apiVersion: v1
kind: Namespace
metadata: {name: shop}
---
apiVersion: v1
kind: ResourceQuota
metadata: {name: q, namespace: shop}
spec:
  hard: {pods: "10", requests.memory: 4Gi, requests.cpu: "2"}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: cart, namespace: shop}
spec:
  template:
    spec:
      containers:
      - {name: c, image: x, command: ["run"]}
YEOF
o=$($C convert -f $T/ns.yaml)
echo "$o" | grep -q '"name":"cart","namespace":"shop"' && echo "$o" | grep -q "run: colony quota set shop --pods 10 --mem 4G --cpu 2" && ok "namespace kept; ResourceQuota becomes a quota command" || ko "ns convert: $o"
$C convert -f $T/ed.yaml | grep -q '"namespace"' && ko "a workload without metadata.namespace got one" || ok "no namespace without metadata.namespace"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
