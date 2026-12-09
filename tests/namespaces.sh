#!/bin/sh
# Namespaces: the namespace field, get -n, namespaces (counts and quota),
# quotas (pods, mem, cpu) refused at apply, NAME.NS and
# NAME.NS.svc.cluster.local host names, namespace delete; locally and on a server.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
AG=""; PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
pod() { printf '{"name":"%s","namespace":"%s","replicas":%s,"mem":"%s","cmd":["sleep","60"]%s}' "$1" "$2" "$3" "$4" "${5:-}" > $T/p.json; $C apply -f $T/p.json; }
run() {
  where=$1
  $C quota set team-a --pods 3 --mem 300M >/dev/null || ko "$where quota set"
  pod a1 team-a 2 100M >/dev/null && pod b1 team-b 1 50M >/dev/null && pod d1 "" 1 50M >/dev/null || ko "$where apply"
  o=$(pod a2 team-a 2 50M 2>&1); [ $? -ne 0 ] && echo "$o" | grep -q "4 instances > 3" && ok "$where: pod quota refuses a 4th instance" || ko "$where pods quota: $o"
  o=$(pod a2 team-a 1 200M 2>&1); [ $? -ne 0 ] && echo "$o" | grep -q "memory 400M > 300M" && ok "$where: memory quota refuses" || ko "$where mem quota: $o"
  o=$(pod a2 team-a 1 "" 2>&1); [ $? -ne 0 ] && echo "$o" | grep -q "set mem" && ok "$where: a pod without mem is refused under a memory quota" || ko "$where nomem: $o"
  pod a1 team-a 3 100M >/dev/null && ok "$where: re-applying a pod counts it once (3 of 3)" || ko "$where reapply"
  pod a1 team-a 2 100M >/dev/null
  $C namespaces | grep -q '"name":"team-a","pods":1,"instances":2,"quota":{"namespace":"team-a","pods":3,"mem":"300M"' && $C namespaces | grep -q '"name":"default","pods":1' && ok "$where: namespaces lists counts and quota" || ko "$where list: $($C namespaces)"
  waitfor '[ "$($C get -n team-a | grep -o "\"name\":\"a1-[0-9]\"" | wc -l)" -eq 2 ]' && ! $C get -n team-a | grep -q '"pod":"b1"' && ok "$where: get -n shows only that namespace" || ko "$where get -n: $($C get -n team-a)"
  o=$($C namespace delete team-a); echo "$o" | grep -q '"deleted":\["a1"\]' && ! $C namespaces | grep -q team-a && $C namespaces | grep -q team-b && ok "$where: namespace delete removes its pods and quota only" || ko "$where ns delete: $o $($C namespaces)"
  printf '{"name":"x","namespace":"Bad_NS","cmd":["x"]}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "$where: bad namespace name refused" || ko "$where bad ns"
  $C namespace delete team-b >/dev/null; $C namespace delete default >/dev/null
}
run local
# host names: NAME.NS on a service, from the agent's view
printf '{"name":"web","namespace":"shop","net":"host","expose":%s,"cmd":["sleep","60"]}' $("$(dirname "$0")/freeport") > $T/w.json; $C apply -f $T/w.json >/dev/null
$C agent --interval 50 2>/dev/null & AG=$!
waitfor 'grep -q " web web.colony web.shop web.shop.svc.cluster.local" $T/l/view/hosts 2>/dev/null' && ok "service names: web.shop and web.shop.svc.cluster.local" || ko "hosts: $(cat $T/l/view/hosts 2>&1)"
$C delete web >/dev/null; waitfor '! $C get | grep -q web-0'; kill $AG; AG=""
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=ns-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
run server
$C quota set ops --pods 2 >/dev/null; $C export > $T/e.json; $C quota delete ops >/dev/null
$C import -f $T/e.json >/dev/null && $C namespaces | grep -q '"name":"ops","pods":0,"instances":0,"quota":{"namespace":"ops","pods":2' && ok "quotas survive export and import" || ko "export quotas: $($C namespaces)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
