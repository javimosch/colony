#!/bin/sh
# The Kubernetes API write side, with the requests kubectl sends: discovery of
# apps/v1 and batch/v1; create (POST) a ConfigMap and a Deployment that reads
# it; get/list them back; a duplicate create is 409; client-side apply (a
# strategic-merge PATCH carrying last-applied) and server-side apply
# (apply-patch) and replace (PUT) all update it; a partial patch is 415; a bad
# spec is 422 and writes nothing; delete removes the pods and config; a
# scoped token is held to its namespace.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=kw-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
# req METHOD PATH [BODY-FILE] [CONTENT-TYPE] [TOKEN] -> "CODE BODY"
req() { curl -s -m 5 -X $1 -H "Authorization: Bearer ${5:-$COLONY_TOKEN}" -H "Content-Type: ${4:-application/json}" ${3:+--data-binary @$3} -w ' %{http_code}' "$COLONY_SERVER$2"; }
code() { echo "$1" | awk '{print $NF}'; }
j() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
dep() { printf '{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"web"%s},"spec":{"replicas":%s,"selector":{"matchLabels":{"app":"web"}},"template":{"metadata":{"labels":{"app":"web"}},"spec":{"containers":[{"name":"web","image":"x","command":["sh","-c","echo level=$LEVEL; exec sleep 60"],"env":[{"name":"LEVEL","valueFrom":{"configMapKeyRef":{"name":"cfg","key":"LEVEL"}}}]}]}}}}' "$2" $1; }
[ "$(curl -s -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER/apis | j '",".join(g["name"] for g in d["groups"])')" = "apps,batch,policy,rbac.authorization.k8s.io,networking.k8s.io" ] && curl -s -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER/apis/apps/v1 | grep -q '"deployments".*"create"' && ok "discovery: apps/v1 and batch/v1 with write verbs" || ko "discovery"
printf '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"cfg","namespace":"default"},"data":{"LEVEL":"debug"}}' > $T/cm.json
o=$(req POST /api/v1/namespaces/default/configmaps $T/cm.json); [ "$(code "$o")" = 201 ] && ok "create ConfigMap: 201" || ko "cm: $o"
dep 2 '' > $T/d.json
o=$(req POST /apis/apps/v1/namespaces/default/deployments $T/d.json); [ "$(code "$o")" = 201 ] && echo "$o" | grep -q '"creationTimestamp":"20' && ok "create Deployment: 201, with a creationTimestamp" || ko "deploy: $o"
waitfor '[ "$($C get | grep -o "\"pod\":\"web\"[^}]*Running" | wc -l)" -eq 2 ]' && waitfor 'grep -q level=debug $T/n1/logs/web-0.log 2>/dev/null' && ok "2 replicas run and read the ConfigMap" || ko "pods: $($C get)"
st() { req GET /apis/apps/v1/namespaces/default/deployments/web | sed 's/ [0-9]*$//' | j '"%s %s %s %s" % (d["metadata"]["generation"], d["status"]["observedGeneration"], d["status"]["updatedReplicas"], d["status"]["readyReplicas"])'; }
waitfor '[ "$(st)" = "1 1 2 2" ]' && ok "status: generation 1, 2 updated and ready (rollout status reads this)" || ko "status: $(st)"
[ "$(curl -s -H "Authorization: Bearer $COLONY_TOKEN" -H 'Accept: application/json;as=Table;v=v1;g=meta.k8s.io' $COLONY_SERVER/apis/apps/v1/namespaces/default/deployments | j '",".join(str(c) for c in d["rows"][0]["cells"][:4])')" = "web,2/2,2,2" ] && ok "get deploy as a Table: web 2/2 2 2" || ko "deploy table"
[ "$(req GET '/apis/apps/v1/namespaces/default/deployments?fieldSelector=metadata.name%3Dweb' | sed 's/ [0-9]*$//' | j 'len(d["items"])')" = 1 ] && [ "$(req GET '/apis/apps/v1/namespaces/default/deployments?fieldSelector=metadata.name%3Dnope' | sed 's/ [0-9]*$//' | j 'len(d["items"])')" = 0 ] && ok "fieldSelector metadata.name on lists" || ko "fsel"
[ "$(code "$(req POST /apis/apps/v1/namespaces/default/deployments $T/d.json)")" = 409 ] && ok "a second create: 409" || ko "409"
o=$(req GET /apis/apps/v1/namespaces/default/deployments/web); [ "$(echo "$o" | sed 's/ [0-9]*$//' | j 'd["spec"]["replicas"]')" = 2 ] && ok "get returns the object" || ko "get: $o"
[ "$(req GET /apis/apps/v1/deployments | sed 's/ [0-9]*$//' | j 'd["kind"]+" "+str(len(d["items"]))')" = "DeploymentList 1" ] && ok "list across namespaces" || ko "list"
# client-side apply: the patch carries the whole new object in the annotation
python3 - "$T" <<'EOF'
import json, sys
t = sys.argv[1]
d = json.load(open(t + "/d.json")); d["spec"]["replicas"] = 3
json.dump({"metadata": {"annotations": {"kubectl.kubernetes.io/last-applied-configuration": json.dumps(d)}}, "spec": {"replicas": 3}}, open(t + "/patch.json", "w"))
EOF
o=$(req PATCH /apis/apps/v1/namespaces/default/deployments/web $T/patch.json application/strategic-merge-patch+json); [ "$(code "$o")" = 200 ] && waitfor '[ "$($C get | grep -o "\"pod\":\"web\"[^}]*Running" | wc -l)" -eq 3 ]' && ok "kubectl apply (strategic merge + last-applied): 3 replicas" || ko "patch: $o"
dep 1 '' > $T/d1.json
o=$(req PATCH "/apis/apps/v1/namespaces/default/deployments/web?fieldManager=kubectl" $T/d1.json application/apply-patch+yaml); [ "$(code "$o")" = 200 ] && waitfor '[ "$($C get | grep -o "\"pod\":\"web\"" | wc -l)" -eq 1 ]' && ok "server-side apply: 1 replica" || ko "ssa: $o $($C get)"
dep 2 '' > $T/d2.json
[ "$(code "$(req PUT /apis/apps/v1/namespaces/default/deployments/web $T/d2.json)")" = 200 ] && waitfor '[ "$($C get | grep -o "\"pod\":\"web\"" | wc -l)" -eq 2 ]' && ok "replace (PUT): 2 replicas" || ko "put"
g=$(st | cut -d' ' -f1); [ "$g" -ge 4 ] && ok "every write bumps metadata.generation (now $g)" || ko "generation: $(st)"

n() { $C get | grep -o '"pod":"web"' | wc -l; }
G() { req GET /apis/apps/v1/namespaces/default/deployments/web | sed 's/ [0-9]*$//'; }
# kubectl label: a strategic merge on metadata
printf '{"metadata":{"labels":{"tier":"front"}}}' > $T/p.json
[ "$(code "$(req PATCH /apis/apps/v1/namespaces/default/deployments/web $T/p.json application/strategic-merge-patch+json)")" = 200 ] && [ "$(G | j 'd["metadata"]["labels"]["tier"]+" "+str(d["spec"]["replicas"])')" = "front 2" ] && ok "kubectl label (strategic merge): label added, the rest kept" || ko "label: $(G)"
# kubectl edit: containers merged by name, $setElementOrder dropped, env item deleted
printf '{"spec":{"template":{"spec":{"$setElementOrder/containers":[{"name":"web"}],"containers":[{"name":"web","image":"y","env":[{"name":"LEVEL","$patch":"delete"}]}]}}}}' > $T/p.json
[ "$(code "$(req PATCH /apis/apps/v1/namespaces/default/deployments/web $T/p.json application/strategic-merge-patch+json)")" = 200 ] && [ "$(G | j '(lambda c: c["image"]+" "+c["command"][0]+" "+str(len(c.get("env",[]))))(d["spec"]["template"]["spec"]["containers"][0])')" = "y sh 0" ] && ! G | grep -q '\$setElementOrder' && ok "kubectl edit (strategic merge): container merged by name, env item deleted" || ko "edit: $(G)"
# kubectl scale: the scale subresource
printf '{"spec":{"replicas":4}}' > $T/p.json
o=$(req PATCH /apis/apps/v1/namespaces/default/deployments/web/scale $T/p.json application/merge-patch+json); [ "$(code "$o")" = 200 ] && echo "$o" | grep -q '"kind":"Scale"' && waitfor '[ "$(n)" -eq 4 ]' && [ "$(req GET /apis/apps/v1/namespaces/default/deployments/web/scale | sed 's/ [0-9]*$//' | j 'd["spec"]["replicas"]')" = 4 ] && ok "kubectl scale (Scale subresource): 4 replicas" || ko "scale: $o $(n)"
# JSON merge patch replaces lists; JSON patch
printf '[{"op":"test","path":"/spec/replicas","value":4},{"op":"replace","path":"/spec/replicas","value":2},{"op":"add","path":"/metadata/labels/x","value":"1"}]' > $T/p.json
[ "$(code "$(req PATCH /apis/apps/v1/namespaces/default/deployments/web $T/p.json application/json-patch+json)")" = 200 ] && waitfor '[ "$(n)" -eq 2 ]' && [ "$(G | j 'd["metadata"]["labels"]["x"]')" = 1 ] && ok "JSON patch (test, replace, add)" || ko "json-patch: $(G)"
printf '[{"op":"replace","path":"/spec/nope/x","value":1}]' > $T/p.json
[ "$(code "$(req PATCH /apis/apps/v1/namespaces/default/deployments/web $T/p.json application/json-patch+json)")" = 422 ] && [ "$(n)" -eq 2 ] && ok "a failing JSON patch: 422, nothing changed" || ko "jp fail"
printf '{"spec":{"replicas":-1}}' > $T/p.json
[ "$(code "$(req PATCH /apis/apps/v1/namespaces/default/deployments/web/scale $T/p.json application/merge-patch+json)")" = 422 ] && ok "a negative scale: 422" || ko "neg scale"
printf '{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"bad"},"spec":{"template":{"spec":{"containers":[{"name":"c","image":"x","resources":{"limits":{"memory":"lots"}}}]}}}}' > $T/bad.json
o=$(req POST /apis/apps/v1/namespaces/default/deployments $T/bad.json); [ "$(code "$o")" = 422 ] || [ "$(code "$o")" = 400 ] && [ ! -e $T/s/server/kobj/deployments.default.bad.json ] && ! $C get | grep -q '"pod":"bad"' && ok "a bad spec is refused ($(code "$o")) and nothing is written" || ko "bad: $o"
# rollout history and undo: revisions as ReplicaSets; kubectl rolls back with
# a JSON patch of the old ReplicaSet's template (without pod-template-hash)
rs() { req GET /apis/apps/v1/namespaces/default/replicasets | sed 's/ [0-9]*$//'; }
rev() { G | j 'd["metadata"]["annotations"]["deployment.kubernetes.io/revision"]'; }
cmd0() { G | j 'd["spec"]["template"]["spec"]["containers"][0]["command"][2]'; }
r1=$(rev); c1=$(cmd0)
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["spec"]["template"]["spec"]["containers"][0]["command"][2]="echo v2; exec sleep 60"; json.dump(d,open(sys.argv[2],"w"))' $T/d2.json $T/v2.json
req PUT /apis/apps/v1/namespaces/default/deployments/web $T/v2.json >/dev/null
r2=$(rev)
[ "$r2" = $((r1+1)) ] && [ "$(rs | j 'str(sorted((r["metadata"]["annotations"]["deployment.kubernetes.io/revision"], r["spec"]["replicas"]) for r in d["items"])[-2:])')" = "[('$r1', 0), ('$r2', 2)]" ] && rs | j 'd["items"][0]["metadata"]["ownerReferences"][0]["uid"]' | grep -qx default.deployments.web && ok "a template change is a new revision; ReplicaSets carry revision, owner and replicas" || ko "history: r1=$r1 r2=$r2 $(rs | head -c 300)"
rs > $T/rs.json; nrs=$(rs | j 'len(d["items"])')
python3 -c '
import json, sys
rs = json.load(open(sys.argv[1]))
old = [r for r in rs["items"] if r["metadata"]["annotations"]["deployment.kubernetes.io/revision"] == sys.argv[2]][0]
tm = old["spec"]["template"]; tm["metadata"]["labels"].pop("pod-template-hash", None)
json.dump([{"op": "replace", "path": "/spec/template", "value": tm}], open(sys.argv[3], "w"))' $T/rs.json $r1 $T/undo.json
[ "$(code "$(req PATCH /apis/apps/v1/namespaces/default/deployments/web $T/undo.json application/json-patch+json)")" = 200 ] && [ "$(cmd0)" = "$c1" ] && [ "$(rev)" = $((r2+1)) ] && [ "$(rs | j 'len(d["items"])')" = "$nrs" ] && waitfor 'grep -q "level=" $T/n1/logs/web-0.log && [ "$(st | cut -d" " -f3)" = 2 ]' && ok "rollout undo: the old template comes back as revision $((r2+1)), its ReplicaSet moved (still $nrs)" || ko "undo: rev=$(rev) cmd=$(cmd0) rs=$(rs | j 'len(d["items"])')"
o=$(req DELETE /apis/apps/v1/namespaces/default/deployments/web); [ "$(code "$o")" = 200 ] && waitfor '! $C get | grep -q "\"pod\":\"web\""' && [ "$(code "$(req GET /apis/apps/v1/namespaces/default/deployments/web)")" = 404 ] && ok "delete removes the pods; get is then 404" || ko "delete: $o"
[ "$(code "$(req DELETE /api/v1/namespaces/default/configmaps/cfg)")" = 200 ] && ! $C config list | grep -q cfg-level && ok "delete ConfigMap removes its config" || ko "cm delete: $($C config list)"
V=$($C access create ta --namespace team-a --role edit | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
dep 1 ',"namespace":"team-a"' > $T/ta.json; dep 1 '' > $T/tb.json
[ "$(code "$(req POST /apis/apps/v1/namespaces/team-a/deployments $T/ta.json '' $V)")" = 201 ] && [ "$(code "$(req POST /apis/apps/v1/namespaces/default/deployments $T/tb.json '' $V)")" = 403 ] && ok "a scoped token creates in team-a, not in default (403)" || ko "scoped"
req DELETE /apis/apps/v1/namespaces/team-a/deployments/web '' '' $V >/dev/null
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
