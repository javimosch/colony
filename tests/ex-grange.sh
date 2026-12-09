#!/bin/sh
# grange (document database) as a colony service: token from a colony secret,
# data in a volume. Crash safety: a writer keeps putting documents while the
# database process is killed with SIGKILL; colony restarts it and every write
# that was acknowledged must still be there. Skips (PASS) without GRANGE_BIN.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
G=${GRANGE_BIN:-$HOME/ai/grange/grange}
[ -x "$G" ] || { echo "skipped: no grange binary"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 30000 + $$ % 3000 * 4 )); SP=$("$(dirname "$0")/freeport")
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG $WR 2>/dev/null; sleep 0.3; pkill -f "$T/" 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
mkdir -p $T/bin && cp "$G" $T/bin/grange; WR=""
TK=$(openssl rand -hex 24); printf %s "$TK" | $C secret set grange-token >/dev/null
printf '{"name":"grange","cmd":["sh","-c","exec /grange/grange serve --db /data/db --port $PORT"],"binds":["%s/bin:/grange:ro"],"volumes":["gdata:/data"],"secrets":["GRANGE_TOKEN=grange-token"],"env":["GRANGE_TELEMETRY=off"],"net":"host","expose":%s,"probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/health"]}' $T $SP > $T/g.json
$C apply -f $T/g.json >/dev/null || ko "apply"
$C agent --interval 200 2>$T/agent.err & AG=$!
waitfor '$C get | grep -q "\"ready\":true"' && ok "ready" || ko "ready: $($C get)"
U=http://127.0.0.1:$SP; H="Authorization: Bearer $TK"
[ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' $U/count)" = 401 ] && ok "no token is 401" || ko "auth"
# writer: one document per request, the id of every acknowledged write is recorded
: > $T/acked
( n=0; while [ $n -lt 400 ]; do
    id=$(curl -s -m 1 -XPOST $U/put -H "$H" -d "{\"doc\":{\"n\":$n}}" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p')
    [ -n "$id" ] && echo "$id" >> $T/acked; n=$((n+1)); done ) & WR=$!
waitfor '[ "$(wc -l < $T/acked)" -ge 100 ]'
IP=$($C get | sed -n 's/.*"port":\([0-9]*\).*/\1/p')
pkill -9 -f -- "grange serve --db /data/db --port $IP" && ok "SIGKILL the database after $(wc -l < $T/acked) acked writes" || ko "kill"
wait $WR; WR=""
waitfor '$C get | grep -q "\"ready\":true"' && ok "colony restarted it ($($C get | sed -n 's/.*"restarts":\([0-9]*\).*/\1/p') restart)" || ko "restart: $($C get)"
A=$(wc -l < $T/acked); miss=0
for id in $(cat $T/acked); do curl -sf -m 2 "$U/get?id=$id" -H "$H" | grep -q "\"$id\"" || miss=$((miss+1)); done
[ $miss -eq 0 ] && ok "all $A acknowledged writes survived the crash" || ko "$miss of $A acked writes lost"
c=$(curl -s -m 2 "$U/count" -H "$H" | sed -n 's/.*"count":\([0-9]*\).*/\1/p')
[ "${c:-0}" -ge "$A" ] && [ "${c:-0}" -le 400 ] && ok "count $c is between acked ($A) and attempted (400)" || ko "count $c, acked $A"
grep -q "$TK" $T/logs/grange-0.log && echo "note this grange prints its token in its startup log line (fixed after grange 0.13.3)" || ok "token not in the instance log"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; tail -3 $T/agent.err; tail -5 $T/logs/grange-0.log; exit 1; }
