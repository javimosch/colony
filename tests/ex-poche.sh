#!/bin/sh
# poche (headless CMS over an embedded grange engine) as a colony service:
# database in a volume, set up with poche's CLI before the pod starts. Checks
# REST with a role token, five long-poll /watch requests held through the
# service proxy at once (all woken by one write), and what a held watcher sees
# when the instance dies: an early end, not a hang. Skips without POCHE_BIN.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
P=${POCHE_BIN:-$HOME/ai/poche/poche}
[ -x "$P" ] || { echo "skipped: no poche binary"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 30000 + $$ % 3000 * 4 )); SP=$("$(dirname "$0")/freeport")
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "$T/" 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
ms() { echo $(( $(date +%s%N) / 1000000 )); }
mkdir -p $T/bin $T/volumes/pdata && cp "$P" $T/bin/poche
pc() { POCHE_DB=$T/volumes/pdata/poche.data POCHE_TELEMETRY=0 POCHE_NO_NUDGE=1 $T/bin/poche "$@"; }
pc init >/dev/null && pc schema define articles title:string views:int >/dev/null && pc role add editor >/dev/null &&
  pc grant editor articles read,create,update >/dev/null && pc schema expose articles read,create,update >/dev/null || ko "poche setup"
TK=$(pc user add bob editor | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
printf '{"name":"poche","cmd":["sh","-c","exec /poche/poche serve $PORT"],"binds":["%s/bin:/poche:ro"],"volumes":["pdata:/data"],"env":["POCHE_DB=/data/poche.data","POCHE_TELEMETRY=0","POCHE_NO_NUDGE=1"],"net":"host","expose":%s,"probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/health"]}' $T $SP > $T/p.json
$C apply -f $T/p.json >/dev/null || ko "apply"
$C agent --interval 200 2>$T/agent.err & AG=$!
waitfor '$C get | grep -q "\"ready\":true"' && ok "ready" || ko "ready: $($C get)"
U=http://127.0.0.1:$SP; H="Authorization: Bearer $TK"
curl -sf -m 2 -H "$H" -XPOST $U/api/articles -d '{"title":"one","views":1}' | grep -q '"_id"' && ok "REST create with a role token" || ko "create"
curl -sf -m 2 -H "$H" $U/api/articles | grep -q '"one"' && ok "REST list" || ko "list"
[ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' $U/api/articles)" != 200 ] && ok "no token refused" || ko "open without token"
S=$(curl -s -m 3 -H "$H" "$U/watch?coll=articles&since=0&timeout=1" | sed -n 's/.*"seq":\([0-9]*\).*/\1/p')
WS=""; for w in 1 2 3 4 5; do curl -s -m 10 -H "$H" "$U/watch?coll=articles&since=$S&timeout=8" > $T/w$w & WS="$WS $!"; done
sleep 1; t0=$(ms); curl -s -m 2 -o /dev/null -H "$H" -XPOST $U/api/articles -d '{"title":"two","views":2}'; wait $WS
n=$(grep -l '"op":"put"' $T/w1 $T/w2 $T/w3 $T/w4 $T/w5 | wc -l)
[ $n -eq 5 ] && ok "5 watchers held through the proxy, all woken by one write ($(( $(ms) - t0 )) ms)" || ko "only $n/5 watchers saw the write"
# a held watcher when the instance dies
S=$(curl -s -m 3 -H "$H" "$U/watch?coll=articles&since=0&timeout=1" | sed -n 's/.*"seq":\([0-9]*\).*/\1/p')
( t=$(ms); curl -s -m 12 -H "$H" "$U/watch?coll=articles&since=$S&timeout=10" > $T/wk; echo "$? $(( $(ms) - t ))" > $T/wk.rc ) & WK=$!
sleep 1; IP=$($C get | sed -n 's/.*"port":\([0-9]*\).*/\1/p'); pkill -9 -f -- "poche serve $IP"; wait $WK
read rc el < $T/wk.rc
[ $el -lt 5000 ] && ok "SIGKILL: held watcher ended ${el} ms in (curl exit $rc), it did not hang" || ko "watcher hung ${el} ms"
waitfor '$C get | grep -q "\"restarts\":[1-9]" && $C get | grep -q "\"ready\":true"' && curl -sf -m 2 -H "$H" $U/api/articles | grep -q '"two"' && ok "restarted; data kept (volume)" || ko "after restart: $($C get)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; tail -3 $T/agent.err; tail -5 $T/logs/poche-0.log; exit 1; }
