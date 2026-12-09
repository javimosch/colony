#!/bin/sh
# vigie (cookieless analytics) as a colony service: admin token from a secret,
# SQLite in a volume. Checks ingest + stats through the service port, a burst of
# 300 events from 8 parallel clients with none lost, and what happens to the
# client address: colony's service proxy is plain TCP, so vigie sees every
# visitor as 127.0.0.1 unless a front HTTP proxy sets X-Forwarded-For and vigie
# trusts it (VIGIE_TRUST_PROXY=1). Skips (PASS) without VIGIE_BIN.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
V=${VIGIE_BIN:-$HOME/ai/vigie/vigie}
[ -x "$V" ] || { echo "skipped: no vigie binary"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 30000 + $$ % 3000 * 4 )); SP=$("$(dirname "$0")/freeport")
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "$T/" 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
mkdir -p $T/bin && cp "$V" $T/bin/vigie
TK=$(openssl rand -hex 24); printf %s "$TK" | $C secret set vigie-admin >/dev/null
spec() { printf '{"name":"vigie","cmd":["sh","-c","exec /vigie/vigie serve --port $PORT --db /data/vigie.db"],"binds":["%s/bin:/vigie:ro"],"volumes":["vdata:/data"],"secrets":["VIGIE_ADMIN_TOKEN=vigie-admin"],"env":["VIGIE_NO_UPDATE_CHECK=1","VIGIE_TELEMETRY=0"%s],"net":"host","expose":%s,"probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/_health"]}' $T "$1" $SP > $T/v.json; }
spec ""; $C apply -f $T/v.json >/dev/null || ko "apply"
$C agent --interval 200 2>$T/agent.err & AG=$!
waitfor '$C get | grep -q "\"ready\":true"' && ok "ready" || ko "ready: $($C get)"
U=http://127.0.0.1:$SP; H="Authorization: Bearer $TK"
UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36"
curl -sf -m 2 -XPOST -H "$H" "$U/api/sites?domain=s.test" | grep -q '"ok":true' && ok "site added over the API" || ko "site add"
[ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "$U/api/stats/overview?site=s.test")" = 403 ] && ok "stats without the token refused (403)" || ko "auth"
st() { curl -s -m 3 -H "$H" "$U/api/stats/overview?site=s.test&since=1d&path=$1" | sed -n "s/.*\"$2\":\([0-9]*\).*/\1/p"; }
# burst: 300 pageviews, 8 clients in parallel
# every client records what it got back; an acknowledged event must be stored
seq 1 300 | xargs -P 8 -I{} sh -c 'curl -s -m 5 -A "$1" -XPOST "$2/api/event" -d "{\"site\":\"s.test\",\"path\":\"/burst\"}" -w "\n%{http_code}\n" | tail -1' _ "$UA" "$U" > $T/codes
acked=$(grep -c '^200$' $T/codes); got=$(st /burst pageviews)
[ "$got" = "$acked" ] && [ "$acked" -ge 295 ] && ok "$acked/300 events acknowledged under 8 parallel clients, all $got stored" || ko "acked $acked, stored $got (codes: $(sort $T/codes | uniq -c | tr '\n' ' '))"
# three visitors from three source addresses, straight through the TCP proxy
for ip in 127.0.0.2 127.0.0.3 127.0.0.4; do curl -s -m 2 --interface $ip -A "$UA" -XPOST $U/api/event -d '{"site":"s.test","path":"/v"}' -o /dev/null; done
n=$(st /v visitors); [ "$n" = 1 ] && ok "known limit: 3 source addresses seen as $n visitor through the TCP proxy" || ko "expected 1 merged visitor, got $n"
# behind a front HTTP proxy: X-Forwarded-For + VIGIE_TRUST_PROXY=1 restore them (the spec change rolls the pod)
spec ',"VIGIE_TRUST_PROXY=1"'; $C apply -f $T/v.json >/dev/null
waitfor '$C rollout vigie | grep -q "\"complete\":true" && $C get | grep -q "\"ready\":true"'
for ip in 203.0.113.2 203.0.113.3 203.0.113.4; do curl -s -m 2 -A "$UA" -H "X-Forwarded-For: $ip" -XPOST $U/api/event -d '{"site":"s.test","path":"/x"}' -o /dev/null; done
n=$(st /x visitors); [ "$n" = 3 ] && ok "with X-Forwarded-For + VIGIE_TRUST_PROXY=1: 3 visitors" || ko "xff visitors $n"
# no front proxy at all: colony's http mode sets X-Forwarded-For itself (and drops forged ones)
spec ',"VIGIE_TRUST_PROXY=1"'; sed -i 's/"expose":/"expose_mode":"http","expose":/' $T/v.json; $C apply -f $T/v.json >/dev/null
waitfor '[ "$(cat $T/svc/$SP.mode 2>/dev/null)" = http ] && $C get | grep -q "\"ready\":true"'
for ip in 127.0.0.5 127.0.0.6 127.0.0.7; do curl -s -m 2 --interface $ip -A "$UA" -H "X-Forwarded-For: 6.6.6.6" -XPOST $U/api/event -d '{"site":"s.test","path":"/h"}' -o /dev/null; done
n=$(st /h visitors); [ "$n" = 3 ] && ok "expose_mode http, no front proxy: 3 visitors from 3 addresses (forged header ignored)" || ko "http mode visitors $n"
[ "$(st /burst pageviews)" = "$acked" ] && ok "data kept across the roll (volume)" || ko "data lost"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; tail -3 $T/agent.err; tail -5 $T/logs/vigie-0.log; exit 1; }
