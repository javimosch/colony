#!/bin/sh
# Ingress TLS: --ingress-tls-port with a cert terminates HTTPS and routes like
# the plain ingress; the app sees X-Forwarded-Proto: https and the real client
# address; a client cannot forge the internal header; plain HTTP still works;
# a large body passes intact; missing cert flags are refused.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
AG=""
cleanup() { $C delete echo >/dev/null 2>&1; [ -n "$AG" ] && sleep 0.6; kill $AG 2>/dev/null; $C agent --once >/dev/null 2>&1; }
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'cleanup; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
B=$("$(dirname "$0")/freeport"); IP=$((B+1)); TP=$((B+2))
openssl req -x509 -newkey rsa:2048 -nodes -keyout $T/k.pem -out $T/c.pem -days 1 -subj /CN=app.test -addext "subjectAltName=DNS:app.test" >/dev/null 2>&1 || ko "openssl"
# echoes the forwarding headers it got, and the size of a POST body
cat > $T/echo.py <<'EOF'
import http.server, os
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        b = ("proto=%s for=%s\n" % (self.headers.get("X-Forwarded-Proto"), self.headers.get("X-Forwarded-For"))).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        n = len(self.rfile.read(int(self.headers["Content-Length"])))
        b = ("got=%d\n" % n).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(os.environ["PORT"])), H).serve_forever()
EOF
printf '{"name":"echo","expose":%s,"net":"host","ingress":["app.test/"],"binds":["%s:/srv:ro"],"cmd":["python3","/srv/echo.py"]}' $B $T > $T/e.json
$C apply -f $T/e.json >/dev/null || ko apply
o=$($C agent --ingress-tls-port $TP 2>&1); [ $? = 80 ] && ok "--ingress-tls-port without --ingress-port and a cert is refused" || ko "flags: $o"
$C agent --interval 100 --ingress-port $IP --ingress-tls-port $TP --ingress-cert $T/c.pem --ingress-key $T/k.pem 2>/dev/null & AG=$!
hs() { curl -s -m 3 --cacert $T/c.pem --resolve app.test:$TP:127.0.0.1 "$@" https://app.test:$TP/; }
waitfor 'hs | grep -q proto=' || ko "https up"
hs | grep -q "proto=https for=127.0.0.1" && ok "HTTPS terminated and routed; the app sees proto=https and the client address" || ko "https: $(hs)"
hs -H "X-Colony-Tls: guess 6.6.6.6" -H "X-Forwarded-For: 6.6.6.6" | grep -q "proto=https for=127.0.0.1" && ok "client-sent forwarding headers are dropped, even over TLS" || ko "forge tls: $(hs -H 'X-Colony-Tls: guess 6.6.6.6')"
curl -s -m 3 -H "Host: app.test" -H "X-Colony-Tls: $(cat $T/l/run/.ingress-secret 2>/dev/null)x 6.6.6.6" http://127.0.0.1:$IP/ | grep -q "proto=http for=127.0.0.1" && ok "plain HTTP still works, and a wrong secret is ignored" || ko "plain"
[ "$(stat -c %a $T/l/run/.ingress-secret)" = 600 ] && ok "the header secret file is owner-only" || ko "secret perm"
head -c 3000000 /dev/urandom > $T/big; hs --data-binary @$T/big -H "Content-Type: application/octet-stream" | grep -q "got=3000000" && ok "a 3 MB body passes through TLS intact" || ko "big: $(hs --data-binary @$T/big)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
