#!/bin/sh
# Ingress: one HTTP listener per node (--ingress-port); pods declare
# "ingress": ["host/path", "/path"]; the most specific host, then the longest
# path prefix wins; 503 when the route has no ready backend, 404 when none matches.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
AG=""
cleanup() { for p in web api shop down; do $C delete $p >/dev/null 2>&1; done; [ -n "$AG" ] && sleep 0.6; kill $AG 2>/dev/null; $C agent --once >/dev/null 2>&1; }
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'cleanup; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
B=$("$(dirname "$0")/freeport" 64); IP=$(( B + 50 ))
srv() { printf '{"name":"%s","expose":%s,"net":"host","ingress":%s,"cmd":["sh","-c","mkdir -p /tmp/w/api && echo %s > /tmp/w/id && echo %s > /tmp/w/api/id && cd /tmp/w && exec python3 -m http.server --bind 127.0.0.1 $PORT"],"ready":["sh","-c","curl -sf http://127.0.0.1:$PORT/id"],"probe_every_ms":200}' $1 $2 "$3" $4 $4 > $T/$1.json; $C apply -f $T/$1.json >/dev/null || ko "apply $1"; }
srv web $B '["/"]' WEB; srv api $((B+1)) '["/api"]' API; srv shop $((B+2)) '["shop.test/","*.shop.test/"]' SHOP
printf '{"name":"down","expose":%s,"net":"host","ingress":["down.test/"],"cmd":["sleep","60"],"ready":["false"],"probe_every_ms":200}' $((B+3)) > $T/down.json; $C apply -f $T/down.json >/dev/null
$C agent --interval 100 --ingress-port $IP 2>/dev/null & AG=$!
g() { curl -s -m 2 -H "Host: $1" http://127.0.0.1:$IP$2; }
waitfor '[ "$(g any.test /id)" = WEB ] && [ "$(g any.test /api/id)" = API ] && [ "$(g shop.test /id)" = SHOP ]'
[ "$(g any.test /id)" = WEB ] && ok "/ routes to web" || ko "/: $(g any.test /id)"
[ "$(g any.test /api/id)" = API ] && ok "/api/... routes to api (longest prefix)" || ko "/api: $(g any.test /api/id)"
[ "$(g shop.test:$IP /api/id)" = SHOP ] && ok "an exact host beats any path rule (port in Host ignored)" || ko "host: $(g shop.test /api/id)"
[ "$(g a.b.shop.test /id)" = SHOP ] && ok "*.shop.test matches a.b.shop.test" || ko "wildcard: $(g a.b.shop.test /id)"
[ "$(g any.test '/api/id?x=1')" = API ] && ok "the query string is ignored for routing" || ko "query"
[ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' -H 'Host: down.test' http://127.0.0.1:$IP/)" = 503 ] && ok "no ready backend: 503" || ko "503"
$C delete web >/dev/null
waitfor "g other.test /x | grep -q \"no route\"" && [ "$(curl -s -m 2 -o /dev/null -w "%{http_code}" -H "Host: other.test" http://127.0.0.1:$IP/x)" = 404 ] && ok "no matching route: 404" || ko "404: $(g other.test /x)"
printf '{"name":"x","expose":5,"net":"host","cmd":["x"],"ingress":["bad host/"]}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; r1=$?
printf '{"name":"x","cmd":["x"],"ingress":["/"]}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; r2=$?
[ $r1 = 85 ] && [ $r2 = 85 ] && ok "bad ingress, and ingress without expose, refused" || ko "validation $r1 $r2"
cat > $T/k.yaml <<'Y'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers:
      - {name: w, image: x, command: ["srv"]}
---
apiVersion: v1
kind: Service
metadata: {name: web-svc}
spec:
  selector: {app: web}
  ports: [{port: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: site}
spec:
  tls: [{hosts: [shop.example]}]
  rules:
  - host: shop.example
    http:
      paths:
      - {path: /, pathType: Prefix, backend: {service: {name: web-svc, port: {number: 8080}}}}
      - {path: /api, pathType: Prefix, backend: {service: {name: web-svc, port: {number: 8080}}}}
Y
o=$($C convert -f $T/k.yaml 2>&1)
echo "$o" | grep -q '"ingress":\["shop.example/","shop.example/api"\]' && echo "$o" | grep -q "tls dropped" && ! echo "$o" | grep -q "Ingress/site\",\"not converted" && ok "convert: Ingress rules become ingress entries on the pod behind the Service" || ko "convert: $o"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
