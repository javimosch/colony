#!/bin/sh
# bkn (backend core over SQLite) as a colony service: admin token, auth secret
# and encryption key come from colony secrets, the database lives in a volume.
# Checks a store write/read and an encrypted KV value through the service port,
# 401 without the token, data across a restart, and admin-token rotation
# (changing the secret rolls the pod). Skips (PASS) without BKN_BIN.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
B=${BKN_BIN:-$HOME/ai/bkn/bin/bkn}
[ -x "$B" ] || { echo "skipped: no bkn binary"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 30000 + $$ % 3000 * 4 )); SP=$("$(dirname "$0")/freeport")
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "$T/" 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 60 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
mkdir -p $T/bin && cp "$B" $T/bin/bkn
A1=$(openssl rand -hex 32); A2=$(openssl rand -hex 32)
printf %s "$A1" | $C secret set bkn-admin >/dev/null
openssl rand -hex 32 | tr -d '\n' | $C secret set bkn-auth >/dev/null
openssl rand -hex 32 | tr -d '\n' | $C secret set bkn-enc >/dev/null
printf '{"name":"bkn","cmd":["sh","-c","exec /bkn/bkn serve --host 127.0.0.1 --port $PORT"],"binds":["%s/bin:/bkn:ro"],"volumes":["bkndata:/data"],"env":["BKN_DATA=/data/bkn.db","BKN_FILES_DIR=/data/files","BKN_NO_NUDGE=1","BKN_TELEMETRY=off","HOME=/data"],"secrets":["BKN_ADMIN_TOKEN=bkn-admin","BKN_AUTH_SECRET=bkn-auth","BKN_ENCRYPTION_KEY=bkn-enc"],"net":"host","expose":%s,"probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/_health"]}' $T $SP > $T/bkn.json
$C apply -f $T/bkn.json >/dev/null || ko "apply"
$C agent --interval 200 2>$T/agent.err & AG=$!
waitfor '$C get | grep -q "\"ready\":true"' && ok "ready" || ko "ready: $($C get)"
U=http://127.0.0.1:$SP
id=$(curl -sf -m 3 -H "Authorization: Bearer $A1" -d '{"title":"hello from colony"}' $U/v1/store/app/notes | sed -n 's/.*"id":"\([^"]*\)".*/\1/p')
[ -n "$id" ] && ok "store write through the service port" || ko "store write"
curl -sf -m 3 -H "Authorization: Bearer $A1" $U/v1/store/app/notes/$id | grep -q "hello from colony" && ok "store read" || ko "store read"
curl -sf -m 3 -H "Authorization: Bearer $A1" -d '{"value":"sk_test_123","type":"encrypted"}' $U/v1/kv/app.stripe >/dev/null &&
  curl -sf -m 3 -H "Authorization: Bearer $A1" $U/v1/kv/app.stripe | grep -q sk_test_123 && ok "encrypted KV round trip (key from a secret)" || ko "kv: $(curl -s -m 3 -H "Authorization: Bearer $A1" $U/v1/kv/app.stripe)"
! grep -rq sk_test_123 $T/volumes/bkndata/ && ok "KV value not in plain text on disk" || ko "plain KV on disk"
c=$(curl -s -m 3 -o /dev/null -w "%{http_code}" $U/v1/store/app/notes/$id); case $c in 401|403) true;; *) false;; esac && ok "no token is refused ($c)" || ko "unauthenticated: $c"
pgrep -f "$A1" >/dev/null && ko "admin token visible in ps" || ok "admin token not in any argv"
# rotate the admin token: the secret change rolls the pod
printf %s "$A2" | $C secret set bkn-admin >/dev/null
waitfor '[ "$(curl -s -m 1 -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $A2" $U/v1/store/app/notes/$id)" = 200 ]' && ok "rotated token works after the roll" || ko "new token: $($C get)"
c=$(curl -s -m 3 -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $A1" $U/v1/store/app/notes/$id); case $c in 401|403) true;; *) false;; esac && ok "old token refused after rotation ($c)" || ko "old token: $c"
curl -sf -m 3 -H "Authorization: Bearer $A2" $U/v1/store/app/notes/$id | grep -q "hello from colony" && ok "data kept across the restart (volume)" || ko "data lost"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; tail -3 $T/agent.err; tail -5 $T/logs/bkn-0.log; exit 1; }
