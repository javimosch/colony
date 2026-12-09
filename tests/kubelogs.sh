#!/bin/sh
# kubectl logs and get -w over the Kubernetes API: /log with tailLines, and
# follow=true streaming new lines as they are written and ending when the
# instance goes; labelSelector on pod lists; watch=true streams ADDED,
# MODIFIED and DELETED events for pods (also as Tables) and for stored
# objects, and a resourceVersion skips the initial ADDED.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=kl-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 --api-port $((PORT+1)) 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
H="Authorization: Bearer $COLONY_TOKEN"
TB='Accept: application/json;as=Table;v=v1;g=meta.k8s.io,application/json'
# ticks: one numbered line every 0.3 s
printf '{"name":"tick","cmd":["sh","-c","i=0; while :; do i=$((i+1)); echo line$i; sleep 0.3; done"]}' > $T/t.json; $C apply -f $T/t.json >/dev/null
printf '{"name":"other","cmd":["sleep","60"]}' > $T/o.json; $C apply -f $T/o.json >/dev/null
waitfor 'grep -q line5 $T/n1/logs/tick-0.log 2>/dev/null' || ko "ticks"
L=$COLONY_SERVER/api/v1/namespaces/default/pods/tick-0/log
[ "$(curl -s -H "$H" "$L?tailLines=2" | wc -l)" = 2 ] && curl -s -H "$H" "$L?tailLines=2" | grep -q '^line[0-9]*$' && ok "logs --tail=2" || ko "tail: $(curl -s -H "$H" "$L?tailLines=2")"
curl -s -N -m 3 -H "$H" "$L?follow=true&tailLines=1" > $T/f.out
n=$(wc -l < $T/f.out); first=$(head -1 $T/f.out | tr -dc 0-9); last=$(tail -1 $T/f.out | tr -dc 0-9)
[ "$n" -ge 6 ] && [ $((last - first + 1)) = "$n" ] && ok "logs -f: $n lines in 3 s, in order, none lost or repeated" || ko "follow: $n lines, $first..$last"
curl -s -N -m 20 -H "$H" "$L?follow=true&tailLines=1" > $T/f2.out & F=$!
sleep 1; $C delete tick >/dev/null
waitfor '! kill -0 $F 2>/dev/null' && ok "logs -f ends when the pod is deleted" || ko "follow did not end"
[ "$(curl -s -H "$H" "$COLONY_SERVER/api/v1/namespaces/default/pods?labelSelector=app%3Dother" | python3 -c 'import json,sys; print(",".join(p["metadata"]["name"] for p in json.load(sys.stdin)["items"]))')" = other-0 ] && ok "labelSelector app=other picks other-0" || ko "selector"
# watch
curl -s -N -m 6 -H "$H" "$COLONY_SERVER/api/v1/namespaces/default/pods?watch=true" > $T/w.out &
curl -s -N -m 6 -H "$H" -H "$TB" "$COLONY_SERVER/api/v1/pods?watch=1&resourceVersion=123" > $T/wt.out &
sleep 1
printf '{"name":"late","cmd":["sleep","60"]}' > $T/l.json; $C apply -f $T/l.json >/dev/null
sleep 2; $C delete late >/dev/null; sleep 3.5
grep -q '"type":"ADDED","object":{"kind":"Pod".*"name":"other-0"' $T/w.out && ok "watch: the current pods come as ADDED" || ko "watch added: $(head -c 300 $T/w.out)"
grep -q '"type":"ADDED".*"name":"late-0"' $T/w.out && grep -q '"type":"MODIFIED".*"name":"late-0".*"phase":"Running"' $T/w.out && grep -q '"type":"DELETED".*"name":"late-0"' $T/w.out && ok "watch: a new pod is ADDED, MODIFIED to Running, then DELETED" || ko "watch: $(cut -c1-120 $T/w.out)"
python3 -c 'import json,sys; [json.loads(l) for l in open(sys.argv[1]) if l.strip()]' $T/w.out && ok "every watch line is one JSON event" || ko "json lines"
! grep -q '"name":"other-0"' $T/wt.out && grep -q '"type":"ADDED","object":{"kind":"Table".*"late-0"' $T/wt.out && ok "watch as Table, after a resourceVersion: no replay, late-0 as a Table row" || ko "table watch: $(cut -c1-160 $T/wt.out)"
# the same streams over https (what kubectl uses): a TLS server on the same state
TP=$((PORT+5))
openssl req -x509 -newkey rsa:2048 -nodes -keyout $T/k.pem -out $T/c.pem -days 1 -subj /CN=localhost -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
COLONY_HOME=$T/s $C serve --port $TP --tls-cert $T/c.pem --tls-key $T/k.pem 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 --cacert $T/c.pem https://127.0.0.1:$TP/_health >/dev/null"
$C apply -f $T/t.json >/dev/null; waitfor '$C get | grep -q "\"name\":\"tick-0\"[^}]*Running"' && sleep 1
curl -s -N -m 2 --cacert $T/c.pem -H "$H" "https://127.0.0.1:$TP/api/v1/namespaces/default/pods/tick-0/log?follow=true&tailLines=1" > $T/fs.out
[ "$(wc -l < $T/fs.out)" -ge 4 ] && ok "logs -f over https" || ko "https follow: $(cat $T/fs.out)"
curl -s -N -m 2 --cacert $T/c.pem -H "$H" "https://127.0.0.1:$TP/api/v1/pods?watch=true" > $T/ws.out
grep -q '"type":"ADDED".*"tick-0"' $T/ws.out && ok "watch over https" || ko "https watch: $(head -c 200 $T/ws.out)"
$C delete tick >/dev/null
$C delete other >/dev/null
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
