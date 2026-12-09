#!/bin/sh
# helm charts whose containers run inside their own image (spore VMs, the
# server started with COLONY_VM_KERNEL): the stock `helm create` chart (nginx,
# no command: the image's entrypoint), and the public Bitnami charts redis,
# postgresql and wordpress (+ mariadb): commands written for the image's
# filesystem, initContainers, shared emptyDirs, projected secrets,
# runAsUser/fsGroup, exec probes, StatefulSet volumes, Service names between
# VMs, an Ingress. Needs helm, KVM, spore, a kernel and Docker Hub (skips
# otherwise); about 8 minutes, outside the 30 s suite.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
K=${COLONY_SPIKE_KERNEL:-$HOME/.cache/colony-spike/x/boot/vmlinuz-6.8.0-151-generic}
export COLONY_SPORE=${COLONY_SPORE:-$HOME/ai/spore/build/spore}
if ! command -v helm >/dev/null || ! command -v psql >/dev/null || [ ! -r "$K" ] || [ ! -x "$COLONY_SPORE" ] || [ ! -w /dev/kvm ] || ! curl -s -m 5 -o /dev/null https://registry-1.docker.io/v2/; then echo "skipped: no helm/psql/kernel/spore/kvm/Docker Hub"; echo PASS; exit 0; fi
rm -rf -- /tmp/colony-tests/helm-vm; mkdir -p /tmp/colony-tests/helm-vm; T=/tmp/colony-tests/helm-vm; unset COLONY_SERVER
PIDS=""
trap 'kill $PIDS 2>/dev/null; for v in $(pgrep -f "/tmp/colony-tests/helm-vm/"); do kill $v 2>/dev/null; done; sleep 0.5; rm -rf -- /tmp/colony-tests/helm-vm' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { n=$2; i=0; while [ $i -lt $n ]; do eval "$1" && return 0; sleep 1; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=hv-$$ COLONY_SERVER=http://127.0.0.1:$PORT
openssl req -x509 -newkey rsa:2048 -nodes -keyout $T/k.pem -out $T/c.pem -days 1 -subj /CN=localhost -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
COLONY_VM_KERNEL=$K COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
COLONY_VM_KERNEL=$K COLONY_HOME=$T/s $C serve --port $((PORT+5)) --tls-cert $T/c.pem --tls-key $T/k.pem 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null" 15
COLONY_HOME=$T/n1 $C node --name n1 --interval 200 --api-port $((PORT+1)) --ingress-port $((PORT+2)) 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready' 15
COLONY_SERVER=https://127.0.0.1:$((PORT+5)) $C kubeconfig --ca $T/c.pem > $T/kc 2>/dev/null; chmod 600 $T/kc
export KUBECONFIG=$T/kc HELM_CACHE_HOME=$T/hc HELM_CONFIG_HOME=$T/hcfg HELM_DATA_HOME=$T/hd
h() { timeout 90 helm "$@" 2>&1; }
ready() { $C get | grep -q "\"pod\":\"$1\"[^}]*\"ready\":true"; }
port() { $C get | grep -o "\"pod\":\"$1\"[^}]*" | grep -o '"port":[0-9]*' | cut -d: -f2; }
(cd $T && HELM_CACHE_HOME=$T/hc HELM_CONFIG_HOME=$T/hcfg HELM_DATA_HOME=$T/hd helm create demo >/dev/null 2>&1)
o=$(h install demo $T/demo); echo "$o" | grep -q "STATUS: deployed" && waitfor 'ready demo' 120 && curl -s -m 3 http://127.0.0.1:$(port demo)/ | grep -q "Welcome to nginx" && ok "stock helm create chart: nginx from its image entrypoint, ready, serving" || ko "stock: $o $($C get | head -c 300) $(tail -3 $T/n1/logs/demo-0.log)"
h uninstall demo >/dev/null
o=$(h install r oci://registry-1.docker.io/bitnamicharts/redis --set architecture=standalone,auth.enabled=false); echo "$o" | grep -q "STATUS: deployed" && waitfor 'ready r-redis-master' 150 && [ "$(printf 'SET k helm-ok\r\nGET k\r\nQUIT\r\n' | timeout 5 nc 127.0.0.1 $(port r-redis-master) | tr -d '\r' | sed -n 3p)" = helm-ok ] && ok "Bitnami redis chart: ready, SET/GET over RESP" || ko "redis: $(echo "$o" | head -3) $($C get | head -c 300) $(tail -3 $T/n1/logs/r-redis-master-0.log)"
sleep 25; $C get | grep -q '"pod":"r-redis-master"[^}]*"restarts":0' && ok "redis stays up (its exec probes run in the VM)" || ko "restarts: $($C get | head -c 300)"
h uninstall r >/dev/null
o=$(h install pg oci://registry-1.docker.io/bitnamicharts/postgresql --set auth.postgresPassword=pw); echo "$o" | grep -q "STATUS: deployed" && waitfor 'ready pg-postgresql' 180 && [ "$(PGPASSWORD=pw timeout 10 psql -h 127.0.0.1 -p $(port pg-postgresql) -U postgres -tAc "create table t(x text); insert into t values('helm-pg'); select x from t" 2>&1 | tail -1)" = helm-pg ] && ok "Bitnami postgresql chart: ready, SQL through the pod port" || ko "postgresql: $(echo "$o" | head -3) $($C get | head -c 300) $(grep -av '^\[ ' $T/n1/logs/pg-postgresql-0.log | tail -3)"
h uninstall pg >/dev/null
o=$(h install wp oci://registry-1.docker.io/bitnamicharts/wordpress --set ingress.enabled=true,ingress.hostname=wp.local,wordpressPassword=pw,mariadb.auth.rootPassword=rp,mariadb.auth.password=dp); echo "$o" | grep -q "STATUS: deployed" && waitfor 'ready wp-mariadb && ready wp-wordpress' 400 && curl -s -m 10 -H "Host: wp.local" http://127.0.0.1:$((PORT+2))/ | grep -q "<title>User&#039;s Blog!</title>" && ok "Bitnami wordpress chart (+ mariadb): ready, the blog through its Ingress" || ko "wordpress: $(echo "$o" | head -3) $($C get | head -c 400) $(grep -av '^\[ ' $T/n1/logs/wp-wordpress-0.log | tail -3)"
h uninstall wp >/dev/null
waitfor '[ "$($C get)" = "[]" ] && ! pgrep -f "$T/n1/run/" >/dev/null' 30 && ok "uninstall stops the VMs" || ko "left: $($C get | head -c 200) $(pgrep -fa "$T/n1/run/" | cut -c1-100)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
