#!/bin/sh
# Config and secrets as files: colony config set + files: ["/dir/name=config:X"
# | "=secret:X"]. Checks contents in the jail, read-only mounts, a config change
# rolls the pod, a missing config is a reason (not a crash), bad paths are
# refused, secret/config lists stay apart, and a cluster node receives the
# values it needs.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; sleep 0.3; pkill -f "colony-ftest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 60 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
export COLONY_HOME=$T/l; unset COLONY_SERVER
printf 'listen = 8080\n' | $C config set app-conf >/dev/null
printf 's3cr3t-key' | $C secret set tls-key >/dev/null
[ "$($C config list)" = '["app-conf"]' ] && [ "$($C secret list)" = '["tls-key"]' ] && ok "config and secret lists stay apart" || ko "lists: $($C config list) $($C secret list)"
printf '{"name":"f","cmd":["sh","-c","cat /config/app.conf /config/sub/x.conf; echo; cat /creds/tls.key; echo; touch /config/new 2>/dev/null && echo WRITABLE || echo READONLY; exec sleep 300 # colony-ftest-%s"],"files":["/config/app.conf=config:app-conf","/config/sub/x.conf=config:app-conf","/creds/tls.key=secret:tls-key"]}' $$ > $T/f.json
$C apply -f $T/f.json >/dev/null || ko "apply"
$C agent --interval 200 2>/dev/null & AG=$!; PIDS="$PIDS $AG"
waitfor 'grep -q READONLY $T/l/logs/f-0.log 2>/dev/null || grep -q WRITABLE $T/l/logs/f-0.log 2>/dev/null'
[ "$(grep -c 'listen = 8080' $T/l/logs/f-0.log)" -eq 2 ] && ok "config mounted at two paths (nested dir too)" || ko "config content: $(cat $T/l/logs/f-0.log)"
grep -q 's3cr3t-key' $T/l/logs/f-0.log && ok "secret mounted as a file" || ko "secret file"
grep -q READONLY $T/l/logs/f-0.log && ok "files are read-only in the jail" || ko "files writable"
! pgrep -af "s3cr3t-key" >/dev/null && ok "secret value in no argv" || ko "secret in argv"
[ "$(stat -c %a $T/l/run/f-0.files/creds/tls.key)" = 600 ] && ok "rendered file is owner-only on the host" || ko "mode $(stat -c %a $T/l/run/f-0.files/creds/tls.key)"
printf 'listen = 9090\n' | $C config set app-conf >/dev/null
waitfor 'grep -q "listen = 9090" $T/l/logs/f-0.log' && ok "a config change rolls the pod (new content)" || ko "no roll: $(tail -3 $T/l/logs/f-0.log)"
printf '{"name":"m","cmd":["sleep","1"],"files":["/config/a=config:nope"]}' > $T/m.json; $C apply -f $T/m.json >/dev/null
waitfor '$C get | grep -q "config nope"' && ok "missing config shows as a reason" || ko "reason: $($C get | grep -o '"name":"m-0"[^}]*')"
for bad in '/top=config:a' '/usr/x/y=config:a' '/c/../etc/x=config:a' '/c/x=file:a' '/c/x=config:A_B'; do
  printf '{"name":"b","cmd":["true"],"files":["%s"]}' "$bad" > $T/b.json
  $C apply -f $T/b.json >/dev/null 2>&1; [ $? = 85 ] || ko "accepted bad files entry $bad"
done; ok "bad files entries refused (85)"
printf '{"name":"b","cmd":["true"],"files":["/data/x=config:a"],"volumes":["v:/data"]}' > $T/b.json
$C apply -f $T/b.json >/dev/null 2>&1; [ $? = 85 ] && ok "files and a volume on the same directory refused" || ko "overlap accepted"
kill $AG
# cluster: the node gets the config it needs from the server
PORT=$("$(dirname "$0")/freeport"); export COLONY_TOKEN=f-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.3
COLONY_HOME=$T/n $C node --name n1 --interval 200 2>/dev/null & PIDS="$PIDS $!"
printf 'mode = cluster\n' | $C config set cl-conf >/dev/null
[ "$($C config list)" = '["cl-conf"]' ] && ok "cluster config list" || ko "cluster list: $($C config list)"
printf '{"name":"c","cmd":["sh","-c","cat /etc2/c.conf; exec sleep 300 # colony-ftest-%s"],"files":["/etc2/c.conf=config:cl-conf"]}' $$ > $T/c.json; $C apply -f $T/c.json >/dev/null
waitfor 'grep -q "mode = cluster" $T/n/logs/c-0.log 2>/dev/null' && ok "cluster node received the config and mounted it" || ko "cluster: $($C get)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
