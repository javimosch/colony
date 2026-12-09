#!/bin/sh
# Networking (k3s gap 3): service names in /etc/hosts (name, name.colony), the
# live read-only /colony directory (services.env, hosts), and expose_mode http,
# where the proxy replaces client-supplied forwarding headers with the real
# client address and closes after each request.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
command -v python3 >/dev/null || { echo "skipped: no python3"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 30000 + $$ % 3000 * 4 )); AP=$("$(dirname "$0")/freeport"); LP=$(( AP + 5 )); TP=$(( AP + 9 ))
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "colony-ntest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 60 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
mkdir -p $T/srv && cat > $T/srv/echo.py <<'PY'
import http.server, os, sys
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def _r(self):
        n = int(self.headers.get("Content-Length") or 0); body = self.rfile.read(n) if n else b""
        out = ("xff=%s|real=%s|proto=%s|fwd=%s|body=%s|path=%s" % (self.headers.get_all("X-Forwarded-For"), self.headers.get("X-Real-IP"), self.headers.get("X-Forwarded-Proto"), self.headers.get("Forwarded"), body.decode(), self.path)).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)
    do_GET = _r; do_POST = _r
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(os.environ["PORT"])), H).serve_forever()
PY
printf '{"name":"api","cmd":["sh","-c","exec python3 /srv/echo.py # colony-ntest-%s"],"binds":["%s/srv:/srv:ro"],"net":"host","expose":%s,"expose_mode":"http","probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/"]}' $$ $T $AP > $T/api.json
printf '{"name":"tcpsvc","cmd":["sh","-c","exec python3 /srv/echo.py # colony-ntest-%s"],"binds":["%s/srv:/srv:ro"],"net":"host","expose":%s,"probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/"]}' $$ $T $TP > $T/tcp.json
$C apply -f $T/api.json >/dev/null && $C apply -f $T/tcp.json >/dev/null || ko "apply"
$C agent --interval 200 2>$T/agent.err & AG=$!
waitfor '[ "$($C get | grep -o "\"ready\":true" | wc -l)" -eq 2 ]' && ok "services ready" || ko "ready: $($C get)"
# client pod: resolves names, calls api by name, and watches /colony live
printf '{"name":"cli","cmd":["sh","-c","getent hosts api api.colony | sed s/^/HOST:/; curl -s -m 2 http://api:%s/byname | sed s/^/BYNAME:/; echo; while :; do grep -h LATE /colony/services.env | sed s/^/LIVE:/; sleep 0.3; done # colony-ntest-%s"],"net":"host"}' $AP $$ > $T/cli.json
$C apply -f $T/cli.json >/dev/null
waitfor 'grep -q BYNAME $T/logs/cli-0.log 2>/dev/null'
if cell --help-json 2>/dev/null | grep -q -- --hosts-file; then
[ "$(grep -c '^HOST:127\.77\.' $T/logs/cli-0.log)" -eq 2 ] && ok "api and api.colony resolve in the jail, to the cluster IP" || ko "names: $(grep HOST $T/logs/cli-0.log)"
grep -q 'BYNAME:.*path=/byname' $T/logs/cli-0.log && ok "a pod reaches another service by name (http://api:$AP)" || ko "by name: $(grep BYNAME $T/logs/cli-0.log)"
else echo "skipped service names: this cell has no --hosts-file"; fi
printf '{"name":"late","cmd":["sh","-c","exec sleep 300 # colony-ntest-%s"],"net":"host","expose":%s}' $$ $LP > $T/late.json; $C apply -f $T/late.json >/dev/null
waitfor 'grep -q "LIVE:COLONY_SVC_LATE=127.0.0.1:$LP" $T/logs/cli-0.log' && ok "a service added later appears in /colony/services.env without a restart" || ko "live: $(tail -2 $T/logs/cli-0.log)"
[ "$($C get | grep -o '"name":"cli-0"[^}]*' | grep -o '"restarts":[0-9]*')" = '"restarts":0' ] && ok "client was not restarted" || ko "client restarted"
r=$(curl -s -m 3 --interface 127.0.0.3 -H 'X-Forwarded-For: 6.6.6.6' -H 'Forwarded: for=6.6.6.6' -H 'X-Real-IP: 6.6.6.6' http://127.0.0.1:$AP/h)
echo "$r" | grep -q "xff=\['127.0.0.3'\]|real=127.0.0.3|proto=http|fwd=None" && ok "http mode: real client address, forged headers dropped" || ko "http headers: $r"
r=$(curl -s -m 3 -XPOST -d 'payload-123' http://127.0.0.1:$AP/p); echo "$r" | grep -q "body=payload-123" && ok "http mode: request body passes through" || ko "body: $r"
n=$(curl -s -m 5 http://127.0.0.1:$AP/a http://127.0.0.1:$AP/b | grep -o 'path=/[ab]' | wc -l); [ $n -eq 2 ] && ok "http mode: two requests from one keep-alive client both answered" || ko "keepalive: $n"
r=$(curl -s -m 3 -H 'X-Forwarded-For: 6.6.6.6' http://127.0.0.1:$TP/t); echo "$r" | grep -q "xff=\['6.6.6.6'\]" && ok "tcp mode (default) passes bytes untouched" || ko "tcp: $r"
printf '{"name":"x","cmd":["true"],"expose_mode":"udp","expose":1,"net":"host"}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "bad expose_mode refused" || ko "bad mode accepted"
printf '{"name":"x","cmd":["true"],"volumes":["v:/colony"]}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "/colony is reserved" || ko "/colony accepted"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; tail -3 $T/agent.err; tail -5 $T/logs/cli-0.log; exit 1; }
