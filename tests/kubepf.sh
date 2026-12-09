#!/bin/sh
# kubectl port-forward over the Kubernetes API: SPDY/3.1 tunneled in a
# WebSocket (SPDY/3.1+portforward.k8s.io). The pod has its own network
# (net none) and listens on 127.0.0.1 only; each forwarded connection is an
# error stream and a data stream, header blocks compressed with the SPDY
# dictionary. Several connections share a session; a closed port is reported
# on the error stream; https; scoped tokens need the edit role.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
X=$(cd "$(dirname "$0")" && pwd)/wspf.py
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap '$C delete web >/dev/null 2>&1; sleep 0.5; kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
j() { python3 -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=kp-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 --api-port $((PORT+1)) 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
printf '{"name":"web","cmd":["sh","-c","cd /tmp && echo hello-from-pod > index.html && head -c 200000 /dev/zero | tr \\"\\\\0\\" z > big && exec python3 -m http.server 8099 --bind 127.0.0.1"]}' > $T/p.json; $C apply -f $T/p.json >/dev/null
waitfor '$C get | grep -q "\"pod\":\"web\"[^}]*Running"' || ko "pod: $($C get)"
up() { timeout 3 $X $COLONY_SERVER/api/v1/namespaces/default/pods/web-0/portforward $COLONY_TOKEN 8099 'GET / HTTP/1.0\r\n\r\n' | grep -q 'HTTP/1.0 200'; }
waitfor up || ko "the pod's server never answered"
U=$COLONY_SERVER/api/v1/namespaces/default/pods/web-0/portforward
o=$(timeout 10 $X $U $COLONY_TOKEN 8099 'GET /index.html HTTP/1.0\r\n\r\n' 3)
[ "$(printf %s "$o" | j 'sum(x.endswith("hello-from-pod\n") for x in d["data"])')" = 3 ] && [ "$(printf %s "$o" | j 'd["replies"]')" = 6 ] && ok "3 connections on one session reach the pod's 127.0.0.1:8099 (net none)" || ko "forward: $(printf %s "$o" | head -c 300)"
o=$(timeout 15 $X $U $COLONY_TOKEN 8099 'GET /big HTTP/1.0\r\n\r\n')
[ "$(printf %s "$o" | j 'd["data"][0].split("\r\n\r\n",1)[1].count("z")')" = 200000 ] && ok "200 kB arrive intact" || ko "big: $(printf %s "$o" | head -c 200)"
o=$(timeout 10 $X $U $COLONY_TOKEN 8098 'x')
printf %s "$o" | j 'd["errors"][0]' | grep -q "error forwarding port 8098 to pod web-0" && ok "a closed port: the error stream says so" || ko "closed: $o"
o=$(timeout 10 $X $COLONY_SERVER/api/v1/namespaces/default/pods/nope-0/portforward $COLONY_TOKEN 8099 x); printf %s "$o" | grep -q 404 && ok "unknown pod: 404" || ko "404: $o"
V=$($C access create v --namespace default --role view | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
o=$(timeout 10 $X $U "$V" 8099 x); printf %s "$o" | grep -q 403 && ok "view role: 403" || ko "view: $o"
TP=$((PORT+5))
openssl req -x509 -newkey rsa:2048 -nodes -keyout $T/k.pem -out $T/c.pem -days 1 -subj /CN=localhost -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
COLONY_HOME=$T/s $C serve --port $TP --tls-cert $T/c.pem --tls-key $T/k.pem 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -sk -m 1 https://127.0.0.1:$TP/_health >/dev/null"
o=$(timeout 10 $X https://127.0.0.1:$TP/api/v1/namespaces/default/pods/web-0/portforward $COLONY_TOKEN 8099 'GET /index.html HTTP/1.0\r\n\r\n')
printf %s "$o" | j 'd["data"][0]' | grep -q hello-from-pod && ok "over https" || ko "https: $(printf %s "$o" | head -c 300)"
sleep 0.5; [ -z "$(pgrep -f 'pf 809[89]')" ] && ok "no relay left running" || ko "relays left: $(pgrep -af 'pf 809[89]' | cut -c1-150)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
