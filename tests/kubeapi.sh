#!/bin/sh
# The read-only Kubernetes API subset (what kubectl get needs): /version,
# discovery, nodes, pods (all, per namespace, one), namespaces; Status
# objects for errors; writes refused; a scoped token sees only its
# namespace; colony kubeconfig prints a usable config. If a kubectl binary is
# on PATH, it is also run against the server.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=kube-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
printf '{"name":"web","replicas":2,"cmd":["sleep","30"]}' > $T/w.json; $C apply -f $T/w.json >/dev/null
printf '{"name":"job","namespace":"team-a","cmd":["sh","-c","exit 3"],"restart":"never"}' > $T/j.json; $C apply -f $T/j.json >/dev/null
k() { curl -s -m 3 -H "Authorization: Bearer ${2:-$COLONY_TOKEN}" "$COLONY_SERVER$1"; }
j() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
waitfor '[ "$(k /api/v1/pods | j "sum(p[\"status\"][\"phase\"]==\"Running\" for p in d[\"items\"])")" = 2 ]' || ko "pods up"
[ "$(k /version | j 'd["gitVersion"]')" = v1.30.0-colony ] && [ "$(k /api | j 'd["versions"]')" = "['v1']" ] && ok "/version and /api discovery" || ko "discovery"
[ "$(k /api/v1 | j '",".join(sorted(r["name"] for r in d["resources"]))')" = "configmaps,events,namespaces,nodes,persistentvolumeclaims,pods,secrets,serviceaccounts,services" ] && ok "/api/v1 lists pods, nodes, namespaces, configmaps, secrets, services, serviceaccounts, persistentvolumeclaims" || ko "resources"
[ "$(k /api/v1/nodes | j 'd["kind"]+" "+d["items"][0]["metadata"]["name"]+" "+d["items"][0]["status"]["conditions"][0]["status"]')" = "NodeList n1 True" ] && ok "nodes: n1 Ready" || ko "nodes: $(k /api/v1/nodes)"
[ "$(k /api/v1/pods | j 'len(d["items"])')" = 3 ] && ok "all pods across namespaces" || ko "pods: $(k /api/v1/pods)"
waitfor '[ "$(k /api/v1/namespaces/team-a/pods | j "d[\"items\"][0][\"status\"][\"phase\"]")" = Failed ]' && [ "$(k /api/v1/namespaces/team-a/pods | j 'd["items"][0]["status"]["containerStatuses"][0]["state"]["terminated"]["exitCode"]')" = 3 ] && ok "per namespace; a failed job shows phase Failed, exit code 3" || ko "team-a: $(k /api/v1/namespaces/team-a/pods)"
[ "$(k /api/v1/namespaces/default/pods/web-1 | j 'd["kind"]+" "+d["metadata"]["name"]+" "+d["spec"]["nodeName"]')" = "Pod web-1 n1" ] && ok "one pod by name" || ko "one"
[ "$(k /api/v1/namespaces/default/pods/nope | j 'd["kind"]+" "+str(d["code"])')" = "Status 404" ] && ok "missing pod: a 404 Status object" || ko "404"
[ "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER/api/v1/namespaces/default/pods/web-0)" = 405 ] && $C get | grep -q '"name":"web-0"' && ok "writes refused (405), nothing deleted" || ko "write"
[ "$(curl -s -o /dev/null -w '%{http_code}' $COLONY_SERVER/api/v1/pods)" = 401 ] && ok "no token: 401" || ko "401"
V=$($C access create ta --namespace team-a --role view | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
[ "$(k /api/v1/pods $V | j '",".join(p["metadata"]["namespace"] for p in d["items"])')" = team-a ] && [ "$(k /api/v1/namespaces/default/pods $V | j 'd["code"]')" = 403 ] && [ "$(k /api/v1/nodes $V | j 'd["code"]')" = 403 ] && ok "a scoped token sees only team-a pods; other namespaces and nodes are 403" || ko "scoped"
# events: colony's own, as Kubernetes Events, filtered like kubectl describe does
ev=$(k "/api/v1/namespaces/default/events?fieldSelector=involvedObject.name%3Dweb-1,involvedObject.namespace%3Ddefault,involvedObject.kind%3DPod,involvedObject.uid%3Ddefault.web-1")
[ "$(echo "$ev" | j '",".join(sorted(set(e["involvedObject"]["name"]+"/"+e["reason"] for e in d["items"])))')" = "web-1/Scheduled" ] && ok "events filtered by involvedObject (describe): web-1 Scheduled" || ko "events: $ev"
echo "$ev" | j 'd["items"][0]["lastTimestamp"]' | grep -q "^$(date -u +%Y-%m-%dT%H)" && ok "event timestamps are RFC 3339 UTC" || ko "ts: $(echo "$ev" | j 'd["items"][0]["lastTimestamp"]')"
[ "$(k /api/v1/events | j 'd["kind"]')" = EventList ] && k /api/v1/namespaces/team-a/events | grep -q '"job-0"' && ! k /api/v1/namespaces/team-a/events | grep -q '"web-0"' && ok "events per namespace" || ko "ev ns"
[ "$(curl -s -H "Authorization: Bearer $COLONY_TOKEN" -H 'Accept: application/json;as=Table;v=v1;g=meta.k8s.io' $COLONY_SERVER/api/v1/namespaces/default/events | j '[c["name"] for c in d["columnDefinitions"]]')" = "['Last Seen', 'Type', 'Reason', 'Object', 'Message']" ] && ok "events as a Table (kubectl get events)" || ko "ev table"
$C kubeconfig > $T/kc 2>/dev/null; grep -q "server: $COLONY_SERVER" $T/kc && grep -q "token: $COLONY_TOKEN" $T/kc && ok "colony kubeconfig" || ko "kubeconfig: $(cat $T/kc)"
# kubectl sends its token only over https: a second, TLS server on the same state
TP=$((PORT+5))
openssl req -x509 -newkey rsa:2048 -nodes -keyout $T/k.pem -out $T/c.pem -days 1 -subj /CN=localhost -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
COLONY_HOME=$T/s $C serve --port $TP --tls-cert $T/c.pem --tls-key $T/k.pem 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 --cacert $T/c.pem https://127.0.0.1:$TP/_health >/dev/null"
COLONY_SERVER=https://127.0.0.1:$TP $C kubeconfig --ca $T/c.pem > $T/kcs 2>/dev/null
grep -q "certificate-authority-data: $(base64 -w0 $T/c.pem)" $T/kcs && ok "kubeconfig --ca embeds the CA" || ko "ca: $(cat $T/kcs)"
$C kubeconfig 2>&1 >/dev/null | grep -q "will not send the token over http" && ok "an http server gets a warning" || ko "http warning"
if command -v kubectl >/dev/null; then
  export KUBECONFIG=$T/kcs
  o=$(kubectl get pods -A 2>&1); echo "$o" | grep -q "default .*web-0 .*1/1 .*Running" && echo "$o" | grep -q "team-a .*job-0 .*0/1 .*Error" && ok "kubectl get pods -A" || ko "kubectl pods: $o"
  o=$(kubectl get nodes 2>&1); echo "$o" | grep -q "^n1 .*Ready" && ok "kubectl get nodes" || ko "kubectl nodes: $o"
  o=$(kubectl get pod web-1 -o jsonpath='{.spec.nodeName}' 2>&1); [ "$o" = n1 ] && ok "kubectl get pod web-1 -o jsonpath" || ko "jsonpath: $o"
  kubectl get ns 2>&1 | grep -q "team-a .*Active" && ok "kubectl get ns" || ko "ns: $(kubectl get ns 2>&1)"
  kubectl delete pod web-0 >/dev/null 2>&1; [ $? -ne 0 ] && $C get | grep -q '"name":"web-0"' && ok "kubectl delete is refused" || ko "kubectl delete"
  unset KUBECONFIG
fi
$C delete web >/dev/null; $C delete job >/dev/null
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
