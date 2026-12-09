#!/bin/sh
# RBAC objects in the Kubernetes API (rbac.authorization.k8s.io/v1): Role and
# RoleBinding (namespaced), ClusterRole and ClusterRoleBinding (cluster-wide)
# are stored and served back, as charts ship them; colony does not enforce
# them (its tokens carry fixed roles). A namespace-scoped token cannot touch
# the cluster-wide ones.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=rb-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
req() { curl -s -m 5 -X $1 -H "Authorization: Bearer ${5:-$COLONY_TOKEN}" -H "Content-Type: application/json" ${3:+--data-binary @$3} -w ' %{http_code}' "$COLONY_SERVER$2"; }
code() { echo "$1" | awk '{print $NF}'; }
B=/apis/rbac.authorization.k8s.io/v1
curl -s -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER/apis | grep -q '"name":"rbac.authorization.k8s.io"' && curl -s -H "Authorization: Bearer $COLONY_TOKEN" $COLONY_SERVER$B | python3 -c "import json,sys; d=json.load(sys.stdin); r={x['name']:x['namespaced'] for x in d['resources']}; sys.exit(0 if r=={'roles':True,'rolebindings':True,'clusterroles':False,'clusterrolebindings':False} else 1)" && ok "discovery: the group, namespaced and cluster-wide resources" || ko "discovery"
printf '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"Role","metadata":{"name":"r1","namespace":"default"},"rules":[{"apiGroups":[""],"resources":["pods"],"verbs":["get"]}]}' > $T/role.json
printf '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"RoleBinding","metadata":{"name":"rb1","namespace":"default"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"Role","name":"r1"},"subjects":[{"kind":"ServiceAccount","name":"sa1"}]}' > $T/rb.json
printf '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRole","metadata":{"name":"cr.reader"},"rules":[{"apiGroups":[""],"resources":["nodes"],"verbs":["list"]}]}' > $T/cr.json
printf '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"crb1"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"cr.reader"},"subjects":[{"kind":"User","name":"u"}]}' > $T/crb.json
[ "$(code "$(req POST $B/namespaces/default/roles $T/role.json)")" = 201 ] && [ "$(code "$(req POST $B/namespaces/default/rolebindings $T/rb.json)")" = 201 ] && ok "create Role and RoleBinding: 201" || ko "namespaced create"
[ "$(code "$(req POST $B/clusterroles $T/cr.json)")" = 201 ] && [ "$(code "$(req POST $B/clusterrolebindings $T/crb.json)")" = 201 ] && ok "create ClusterRole and ClusterRoleBinding: 201" || ko "cluster create"
o=$(req GET $B/clusterroles/cr.reader); [ "$(code "$o")" = 200 ] && echo "$o" | grep -q '"nodes"' && ! echo "$o" | grep -q '"namespace"' && ok "a ClusterRole reads back, with no namespace" || ko "get clusterrole: $o"
o=$(req GET $B/clusterroles); echo "$o" | grep -q '"kind":"ClusterRoleList"' && echo "$o" | grep -q cr.reader && ok "list ClusterRoles" || ko "list: $o"
o=$(req GET $B/namespaces/default/rolebindings/rb1); [ "$(code "$o")" = 200 ] && echo "$o" | grep -q '"sa1"' && ok "a RoleBinding reads back" || ko "get rb: $o"
[ "$(code "$(req POST $B/clusterroles $T/cr.json)")" = 409 ] && ok "a second create: 409" || ko "409"
printf '{"metadata":{"name":"x"}}' > $T/x.json
TK=$($C access create ta --namespace team-a --role edit | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
if [ -z "$TK" ]; then ko "no scoped token"; else [ "$(code "$(req GET $B/clusterroles '' '' $TK)")" = 403 ] && ok "a namespace-scoped token: 403 on cluster-wide RBAC" || ko "scoped"; fi
[ "$(code "$(req DELETE $B/clusterroles/cr.reader)")" = 200 ] && [ "$(code "$(req GET $B/clusterroles/cr.reader)")" = 404 ] && ok "delete ClusterRole" || ko "delete"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
