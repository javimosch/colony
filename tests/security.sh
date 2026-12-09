#!/bin/sh
# M16: TLS on the server, per-node join tokens scoped to their own heartbeat.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-sctest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 50 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=127.0.0.1 -addext "subjectAltName=IP:127.0.0.1" -keyout $T/k.pem -out $T/c.pem 2>/dev/null
PORT=$("$(dirname "$0")/freeport"); ADMIN=adm-$$; S=https://127.0.0.1:$PORT
export SSL_CERT_FILE=$T/c.pem
COLONY_HOME=$T/s COLONY_TOKEN=$ADMIN $C serve --port $PORT --tls-cert $T/c.pem --tls-key $T/k.pem >/dev/null 2>&1 & PIDS="$PIDS $!"; sleep 0.4
A() { COLONY_TOKEN=$ADMIN COLONY_SERVER=$S $C "$@"; }
A nodes >/dev/null && ok "admin over TLS (CA via SSL_CERT_FILE)" || ko "TLS admin"
SSL_CERT_FILE=/dev/null COLONY_TOKEN=$ADMIN COLONY_SERVER=$S $C nodes >/dev/null 2>&1; [ $? = 100 ] && ok "untrusted cert refused (100)" || ko "cert not verified"
J=$(A token create n1 | sed 's/.*"token":"\([0-9a-f]*\)".*/\1/')
[ ${#J} -eq 48 ] && ok "token create returns a 192-bit token" || ko "token: $J"
[ "$(stat -c %a $T/s/server/tokens/n1)" = 600 ] && ok "token stored 0600" || ko "token mode"
COLONY_HOME=$T/n1 COLONY_TOKEN=$J COLONY_SERVER=$S $C node --name n1 --api-port 0 --interval 200 2>/dev/null & N1=$!; PIDS="$PIDS $N1"
waitfor 'A nodes | grep -q "\"name\":\"n1\",\"state\":\"Ready\""' && ok "node joins with its join token" || ko "join"
COLONY_HOME=$T/n2 COLONY_TOKEN=$J COLONY_SERVER=$S $C node --name n2 --api-port 0 --interval 200 2>/dev/null & PIDS="$PIDS $!"
sleep 1; A nodes | grep -q '"name":"n2"' && ko "n1 token let n2 join" || ok "a join token cannot impersonate another node"
COLONY_TOKEN=$J COLONY_SERVER=$S $C get >/dev/null 2>&1; [ $? = 90 ] && ok "join token cannot read the API (90)" || ko "join token too strong"
A token revoke n1 >/dev/null; kill $N1; sleep 0.3
COLONY_HOME=$T/n1 COLONY_TOKEN=$J COLONY_SERVER=$S $C node --name n1 --api-port 0 --interval 200 2>$T/n1.err & PIDS="$PIDS $!"
sleep 1; grep -q "401\|90\|token" $T/n1.err && ok "revoked token rejected" || ko "revoke: $(cat $T/n1.err)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
