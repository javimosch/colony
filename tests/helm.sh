#!/bin/sh
# helm against colony's Kubernetes API (skips when helm is missing): install,
# list, upgrade, history, rollback, status and uninstall of a small chart
# (ServiceAccount, ConfigMap, Service, Deployment). helm keeps releases in
# Secrets named sh.helm.release.v1.NAME.vN (dotted names are kept for
# objects colony only stores), finds them by label selector, and validates
# against /openapi/v2 (protobuf).
set -u
command -v helm >/dev/null || { echo "skip: no helm"; echo PASS; exit 0; }
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
CH=$(cd "$(dirname "$0")" && pwd)/helm/hello
rm -rf -- /tmp/colony-tests/helm; mkdir -p /tmp/colony-tests/helm; T=/tmp/colony-tests/helm; unset COLONY_SERVER
PIDS=""
trap 'kill $PIDS 2>/dev/null; for v in $(pgrep -f "/tmp/colony-tests/helm/"); do kill $v 2>/dev/null; done; sleep 0.5; rm -rf -- /tmp/colony-tests/helm' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=hm-$$ COLONY_SERVER=http://127.0.0.1:$PORT
openssl req -x509 -newkey rsa:2048 -nodes -keyout $T/k.pem -out $T/c.pem -days 1 -subj /CN=localhost -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/s $C serve --port $((PORT+5)) --tls-cert $T/c.pem --tls-key $T/k.pem 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 --api-port $((PORT+1)) 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
COLONY_SERVER=https://127.0.0.1:$((PORT+5)) $C kubeconfig --ca $T/c.pem > $T/kc 2>/dev/null; chmod 600 $T/kc
export KUBECONFIG=$T/kc HELM_CACHE_HOME=$T/hc HELM_CONFIG_HOME=$T/hcfg HELM_DATA_HOME=$T/hd
h() { timeout 40 helm "$@" 2>&1; }
msg() { grep -h "message=" $T/n1/logs/web-$1.log 2>/dev/null | tail -1; }
o=$(h install web $CH); echo "$o" | grep -q "STATUS: deployed" && waitfor '[ "$(msg 0)" = message=hello-from-helm ]' && ok "helm install: deployed, the pod reads the chart's ConfigMap" || ko "install: $o $(msg 0)"
waitfor '$C get | grep -q "\"pod\":\"web\".*\"state\":\"Running\""' && grep -q '"expose":8080' $T/s/server/pods/web.json && ok "the chart's Service becomes the pod's expose port (8080)" || ko "expose: $(cat $T/s/server/pods/web.json | head -c 300)"
grep -q "^amp=a&&b<c$" $T/n1/logs/web-0.log && ok "a ConfigMap script with defaultMode 0755 runs as the command; & and < survive helm's JSON escapes" || ko "script: $(cat $T/n1/logs/web-0.log | head -5)"
o=$(h install bare $(dirname $CH)/nocmd); echo "$o" | grep -q "container web (image nginx:1.27) has no command.*COLONY_VM_KERNEL" && ! $C get | grep -q '"pod":"bare"' && ok "a container with no command, no VM kernel: refused, naming the container and image" || ko "nocmd: $o"
h uninstall bare >/dev/null 2>&1
h list | grep -q "^web .*deployed.*hello-0.1.0" && ok "helm list" || ko "list: $(h list)"
o=$(h upgrade web $CH --set message=v2,replicaCount=2); echo "$o" | grep -q "has been upgraded" && waitfor '[ "$(msg 0)" = message=v2 ] && [ "$(msg 1)" = message=v2 ]' && ok "helm upgrade: new value, 2 replicas" || ko "upgrade: $o 0:$(msg 0) 1:$(msg 1)"
[ "$(h history web | grep -c '^[0-9]')" = 2 ] && h history web | grep -q "^2 .*deployed" && ok "helm history: 2 revisions" || ko "history: $(h history web)"
o=$(h rollback web 1); echo "$o" | grep -q "Rollback was a success" && waitfor '[ "$(msg 0)" = message=hello-from-helm ] && ! $C get | grep -q "\"name\":\"web-1\""' && ok "helm rollback 1: the old value, 1 replica" || ko "rollback: $o $(msg 0) $($C get | head -c 300)"
h status web | grep -q "REVISION: 3" && ok "helm status: revision 3" || ko "status: $(h status web)"
# another release beside it does not mix with web (label selectors on Secrets)
o=$(h install other $CH --set message=o); echo "$o" | grep -q "STATUS: deployed" && [ "$(h history other | grep -c '^[0-9]')" = 1 ] && [ "$(h history web | grep -c '^[0-9]')" = 3 ] && ok "a second release keeps its own history" || ko "two releases: $(h history other) $(h history web)"
[ "$(curl -s -H "Authorization: Bearer $COLONY_TOKEN" "$COLONY_SERVER/api/v1/namespaces/default/secrets?labelSelector=owner%3Dhelm,status%20in%20(deployed)" | python3 -c 'import json,sys; print(sorted(i["metadata"]["labels"]["name"] for i in json.load(sys.stdin)["items"]))')" = "['other', 'web']" ] && ok "label selector with 'in': the deployed revision of each release" || ko "selector in"
o=$(h uninstall web); echo "$o" | grep -q uninstalled && waitfor '! $C get | grep -q "\"pod\":\"web\""' && ! h list | grep -q "^web " && ok "helm uninstall: pods and release gone" || ko "uninstall: $o $($C get | head -c 200)"
h uninstall other >/dev/null
waitfor '[ "$($C get)" = "[]" ]' && [ -z "$(ls $T/s/server/kobj 2>/dev/null)" ] && ok "nothing left: no pods, no stored objects" || ko "left: $($C get | head -c 200) $(ls $T/s/server/kobj)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
