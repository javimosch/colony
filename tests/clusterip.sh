#!/bin/sh
# Cluster IPs (127.77/16) and pod IPs (127.78/16): two services on the same
# port, reached by name from a pod; k8s-style *_SERVICE_HOST/PORT; each
# instance on its own IP; the server allocates, nodes agree.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
AG=""; PIDS=""
# the servers never exit by themselves: delete the pods and let colony stop them
cleanup() {
  [ -n "${COLONY_SERVER:-}" ] && $C delete gamma >/dev/null 2>&1 && sleep 1.2
  kill $AG $PIDS 2>/dev/null
  for p in alpha beta cli; do COLONY_SERVER= COLONY_HOME=$T/l $C delete $p >/dev/null 2>&1; done
  COLONY_SERVER= COLONY_HOME=$T/l $C agent --once >/dev/null 2>&1
}
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'cleanup; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
B=$("$(dirname "$0")/freeport" 96); SP=$(( B + 48 ))
srv() { printf '{"name":"%s","expose":%s,"port":%s,"net":"host","cmd":["sh","-c","mkdir -p /tmp/w && echo %s > /tmp/w/id && cd /tmp/w && exec python3 -m http.server --bind 127.0.0.1 $PORT"],"ready":["sh","-c","curl -sf http://127.0.0.1:$PORT/id"],"probe_every_ms":200}' $1 $2 $SP $3 > $T/$1.json; $C apply -f $T/$1.json >/dev/null; }
srv alpha $B ALPHA; srv beta $((B+1)) BETA
$C agent --interval 100 2>/dev/null & AG=$!
waitfor 'grep -q "^BETA_SERVICE_HOST=127.77" $T/l/view/services.env 2>/dev/null && grep -q "^COLONY_SVC_ALPHA_0=" $T/l/view/services.env'
IA=$(sed -n 's/^ALPHA_SERVICE_HOST=//p' $T/l/view/services.env); IB=$(sed -n 's/^BETA_SERVICE_HOST=//p' $T/l/view/services.env)
[ -n "$IA" ] && [ "$IA" != "$IB" ] && grep -q "^ALPHA_SERVICE_PORT=$SP$" $T/l/view/services.env && ok "each service has its own cluster IP ($IA, $IB) and *_SERVICE_HOST/PORT" || ko "env: $(cat $T/l/view/services.env)"
waitfor '[ "$(curl -s -m 1 http://$IA:$SP/id)" = ALPHA ] && [ "$(curl -s -m 1 http://$IB:$SP/id)" = BETA ]' && ok "both answer on the same service port $SP, each on its IP" || ko "cluster IP: $(curl -s -m 1 http://$IA:$SP/id) / $(curl -s -m 1 http://$IB:$SP/id)"
[ "$(curl -s -m 1 http://$IA:$B/id)" = ALPHA ] && ok "the cluster IP also answers on the node port" || ko "node port on cluster IP"
grep -q "^$IA alpha alpha.colony alpha.default alpha.default.svc.cluster.local$" $T/l/view/hosts && ok "hosts: alpha -> its cluster IP" || ko "hosts: $(cat $T/l/view/hosts)"
PA=$(awk '/ alpha-0 /{print $1}' $T/l/view/hosts)
case "$PA" in 127.78.*) [ "$(curl -s -m 1 http://$PA:$SP/id)" = ALPHA ] && grep -q "alpha-0.alpha" $T/l/view/hosts && ok "pod IP: alpha-0 ($PA, alpha-0.alpha) answers on $SP" || ko "pod IP curl";; *) ko "no pod IP: $(cat $T/l/view/hosts)";; esac
printf '{"name":"cli","kind":"job","net":"host","cmd":["sh","-c","curl -s -m 2 http://alpha:%s/id; curl -s -m 2 http://beta.colony:%s/id; curl -s -m 2 http://alpha-0.alpha:%s/id"],"backoff_limit":0}' $SP $SP $SP > $T/cli.json; $C apply -f $T/cli.json >/dev/null
waitfor 'st cli-0 | grep -q Succeeded' && [ "$(cat $T/l/logs/cli-0.log | tr -d '\n')" = ALPHABETAALPHA ] && ok "from a pod: alpha:$SP, beta.colony:$SP, alpha-0.alpha:$SP by name" || ko "in-pod: $(cat $T/l/logs/cli-0.log) $(st cli-0)"
printf '{"name":"x","cmd":["x"],"port":80}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "port without expose refused" || ko "port check"
for p in alpha beta cli; do $C delete $p >/dev/null 2>&1; done; sleep 0.6
kill $AG; AG=""
# a port something else holds is skipped
PB=$("$(dirname "$0")/freeport" 64); python3 -m http.server --bind 127.0.0.1 $PB >/dev/null 2>&1 & HS=$!; sleep 0.4
printf '{"name":"pb","expose":%s,"net":"host","cmd":["sleep","30"]}' $((B+7)) > $T/pb.json
COLONY_PORT_BASE=$PB $C apply -f $T/pb.json >/dev/null; COLONY_PORT_BASE=$PB $C agent --once >/dev/null 2>&1
[ "$(cat $T/l/run/pb-0.port)" = $((PB+1)) ] && ok "a port held by another process is skipped ($PB busy -> $((PB+1)))" || ko "busy port: $(cat $T/l/run/pb-0.port)"
kill $HS; $C delete pb >/dev/null
$C agent --once >/dev/null 2>&1
# cluster: IPs come from the server; both nodes hold the same hosts lines
PORT=$(( B + 10 )); export COLONY_TOKEN=c-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 2>/dev/null & PIDS="$PIDS $!"
COLONY_HOME=$T/n2 $C node --name n2 --interval 100 2>/dev/null & PIDS="$PIDS $!"
B=$((B+20)); SP=$((SP+20)); srv gamma $B GAMMA
waitfor 'grep -q " gamma gamma.colony" $T/n1/view/hosts 2>/dev/null && grep -q " gamma gamma.colony" $T/n2/view/hosts 2>/dev/null'
G1=$(awk '/ gamma gamma.colony/{print $1}' $T/n1/view/hosts); G2=$(awk '/ gamma gamma.colony/{print $1}' $T/n2/view/hosts)
[ -n "$G1" ] && [ "$G1" = "$G2" ] && [ "$G1" = "$(cat $T/s/server/net/127.77-gamma)" ] && ok "cluster: both nodes use the server's cluster IP for gamma ($G1)" || ko "cluster IPs: $G1 / $G2"
waitfor '[ "$(curl -s -m 1 http://$G1:$SP/id)" = GAMMA ]' && ok "cluster: gamma answers on its cluster IP" || ko "cluster curl: $($C get | grep -o "\"name\":\"gamma[^}]*") backends: $(cat $T/n1/svc/ip-$G1 $T/n2/svc/ip-$G1)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
