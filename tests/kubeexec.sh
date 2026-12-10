#!/bin/sh
# kubectl exec over the Kubernetes API: a WebSocket (v5.channel.k8s.io)
# carries stdin, stdout, stderr and a final Status with the exit code; the
# command runs inside the pod's jail (cell exec) on its node. Also over https,
# with large output intact, and refused for view-role and other-namespace
# tokens, unknown pods and plain (non-WebSocket) requests.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
X=$(cd "$(dirname "$0")" && pwd)/wsexec.py
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
j() { python3 -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=ke-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
COLONY_HOME=$T/n1 $C node --name n1 --interval 100 --api-port $((PORT+1)) 2>/dev/null & PIDS="$PIDS $!"
waitfor '$C nodes | grep -q Ready'
printf '{"name":"ex","cmd":["sh","-c","echo inside > /tmp/mark; exec sleep 60"]}' > $T/p.json; $C apply -f $T/p.json >/dev/null
waitfor '$C get | grep -q "\"pod\":\"ex\"[^}]*Running"' || ko "pod: $($C get)"
sleep 0.5
U=$COLONY_SERVER/api/v1/namespaces/default/pods/ex-0/exec
o=$(timeout 10 $X $U $COLONY_TOKEN - sh -c 'echo $(hostname) $(cat /tmp/mark); echo oops >&2; exit 3')
[ "$(printf %s "$o" | j 'd["out"]')" = "ex-0 inside" ] && [ "$(printf %s "$o" | j 'd["err"]')" = oops ] && [ "$(printf %s "$o" | j 'd["status"]["details"]["causes"][0]["message"]')" = 3 ] && [ "$(printf %s "$o" | j 'd["proto"]')" = v5.channel.k8s.io ] && ok "stdout, stderr and exit code 3, inside the pod's jail" || ko "exec: $o"
o=$(timeout 10 $X $U $COLONY_TOKEN 'two
lines' sh -c 'wc -l; echo end')
[ "$(printf %s "$o" | j 'd["out"].split()')" = "['1', 'end']" ] && [ "$(printf %s "$o" | j 'd["status"]["status"]')" = Success ] && ok "stdin reaches the command and closes (v5 close channel)" || ko "stdin: $o"
o=$(timeout 10 $X $U $COLONY_TOKEN - sh -c 'test ! -e /etc/colony-host-marker-$$ && ls / | grep -c . && grep -c "^[0-9]" /proc/self/status >/dev/null; cat /proc/self/status | grep NoNewPrivs')
printf %s "$o" | j 'd["out"]' | grep -q "NoNewPrivs:.1" && ok "the command runs with no_new_privs (cell exec)" || ko "nnp: $o"
# a pid that disappears with its jail: nothing left running after exec
timeout 10 $X $U $COLONY_TOKEN - sh -c 'sleep 0.2' >/dev/null
XP=$(cat $T/n1/run/ex-0.pid); [ -z "$(pgrep -f "cell exec $XP ")" ] && ok "no cell exec left running afterwards" || ko "leftover: $(pgrep -af "cell exec $XP ")"
# -t: a pty in the jail, sized by the resize channel; the exit code still passes
o=$(TTY=91x37 timeout 10 $X $U $COLONY_TOKEN - sh -c 'sleep 1; stty size; tty; exit 5')
[ "$(printf %s "$o" | j 'd["out"].split()[:2]')" = "['37', '91']" ] && printf %s "$o" | j 'd["out"]' | grep -q '^/dev/pts/' && [ "$(printf %s "$o" | j 'd["status"]["details"]["causes"][0]["message"]')" = 5 ] && ok "a TTY: 37x91 after a resize, /dev/pts, exit code 5" || ko "tty: $o"
o=$(TTY=80x24 timeout 10 $X $U $COLONY_TOKEN 'echo typed\nexit\n' sh)
# the output line "typed", after a prompt when the input got to the pty before
# the shell printed it (the echo "echo typed" alone does not match)
printf %s "$o" | j 'd["out"]' | grep -Eq '^([#$] )?typed[[:space:]]*$' && ok "a TTY with stdin: an interactive shell runs what is typed" || ko "tty stdin: $o"
# kubectl going away mid-command (Ctrl-C): the command is killed in the pod
timeout 1.5 $X $U $COLONY_TOKEN - sleep 41.5 >/dev/null 2>&1
waitfor '[ -z "$(pgrep -f "^sleep 41.5$")" ]' && ok "a client that disconnects: its command is killed" || ko "still running: $(pgrep -af "^sleep 41.5$")"
o=$(timeout 15 $X $U $COLONY_TOKEN - sh -c 'head -c 300000 /dev/zero | tr "\0" a')
[ "$(printf %s "$o" | j 'len(d["out"])')" = 300000 ] && ok "300 kB of output arrives intact" || ko "big: $(printf %s "$o" | head -c 200)"
o=$(timeout 10 $X $COLONY_SERVER/api/v1/namespaces/default/pods/nope-0/exec $COLONY_TOKEN - true)
printf %s "$o" | grep -q '404' && ok "unknown pod: 404" || ko "unknown: $o"
[ "$(curl -s -o /dev/null -w %{http_code} -X POST -H "Authorization: Bearer $COLONY_TOKEN" "$U?command=true")" = 400 ] && ok "a plain request (no WebSocket): 400" || ko "plain: $(curl -s -X POST -H "Authorization: Bearer $COLONY_TOKEN" "$U?command=true")"
o=$(timeout 10 $X $U wrong - true); printf %s "$o" | grep -q '401' && ok "wrong token: 401" || ko "401: $o"
$C ns create team-a >/dev/null 2>&1
V=$($C access create v --namespace default --role view | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
E=$($C access create e --namespace default --role edit | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
A=$($C access create a --namespace team-a --role edit | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
o=$(timeout 10 $X $U "$V" - true); printf %s "$o" | grep -q '403' && ok "view role: 403" || ko "view: $o"
o=$(timeout 10 $X $U "$A" - true); printf %s "$o" | grep -q '403' && ok "edit role in another namespace: 403" || ko "other ns: $o"
o=$(timeout 10 $X $U "$E" - echo hi); [ "$(printf %s "$o" | j 'd["out"]')" = hi ] && ok "edit role in the pod's namespace: allowed" || ko "edit: $o"
# https (what kubectl uses): a TLS server on the same state
TP=$((PORT+5))
openssl req -x509 -newkey rsa:2048 -nodes -keyout $T/k.pem -out $T/c.pem -days 1 -subj /CN=localhost -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1
COLONY_HOME=$T/s $C serve --port $TP --tls-cert $T/c.pem --tls-key $T/k.pem 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -sk -m 1 https://127.0.0.1:$TP/_health >/dev/null"
o=$(timeout 15 $X https://127.0.0.1:$TP/api/v1/namespaces/default/pods/ex-0/exec $COLONY_TOKEN 'via tls' sh -c 'cat; head -c 100000 /dev/zero | tr "\0" b')
[ "$(printf %s "$o" | j 'd["out"][:7]+str(len(d["out"]))')" = "via tls100007" ] && ok "over https: stdin and 100 kB back" || ko "https: $(printf %s "$o" | head -c 300)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
