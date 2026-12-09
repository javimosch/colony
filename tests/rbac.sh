#!/bin/sh
# Scoped tokens (RBAC): colony access create/list/revoke/whoami; a view token
# reads its namespace only; an edit token applies and deletes there only,
# cannot take another namespace's pod name, binds, tolerations, priority, or
# secrets/configs/volumes outside NS-...; everything else is 403; revoke works;
# the token is stored only as a hash.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER
PIDS=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $PIDS 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
PORT=$("$(dirname "$0")/freeport"); ADMIN=rb-$$-admintoken; export COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_TOKEN=$ADMIN COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"
waitfor "curl -s -m 1 $COLONY_SERVER/_health >/dev/null"
A() { COLONY_TOKEN=$ADMIN $C "$@"; }
E=$(A access create dev-a --namespace team-a --role edit | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
V=$(A access create read-a --namespace team-a --role view | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
[ -n "$E" ] && [ -n "$V" ] && ok "access create returns a token once" || ko "create"
! grep -rq "$E" $T/s && A access list | grep -q '"name":"dev-a","namespace":"team-a","role":"edit","hash":""' && ok "only a hash is stored; list hides it" || ko "storage: $(A access list)"
Ed() { COLONY_TOKEN=$E $C "$@"; }; Vw() { COLONY_TOKEN=$V $C "$@"; }
Ed access whoami | grep -q '"namespace":"team-a","role":"edit"' && ok "whoami" || ko "whoami: $(Ed access whoami)"
printf '{"name":"other","namespace":"team-b","cmd":["sleep","60"]}' > $T/o.json; A apply -f $T/o.json >/dev/null
printf '{"name":"app","namespace":"team-a","cmd":["sleep","60"]}' > $T/a.json
Ed apply -f $T/a.json | grep -q '"applied":"app"' && ok "edit token applies in its namespace" || ko "edit apply"
Vw get | grep -q '"pod":"app"' && ! Vw get | grep -q '"pod":"other"' && ! Vw get -n team-b | grep -q other && ok "view token sees only its namespace (even with -n other)" || ko "view get: $(Vw get -n team-b)"
deny() { o=$("$@" 2>&1); echo "$o" | grep -q "Forbidden\|403\|forbidden\|needs the cluster token\|namespace\|must be named\|read-only\|taken\|binds\|may only" && ! echo "$o" | grep -q '"ok":true'; }
deny Vw apply -f $T/a.json && ok "view token cannot apply" || ko "view apply"
printf '{"name":"x","namespace":"team-b","cmd":["sleep","60"]}' > $T/x.json; deny Ed apply -f $T/x.json && ok "edit token cannot apply in another namespace" || ko "ns"
printf '{"name":"other","namespace":"team-a","cmd":["sleep","60"]}' > $T/x.json; deny Ed apply -f $T/x.json && A get | grep -q '"pod":"other"' && ok "edit token cannot take another namespace's pod name" || ko "takeover"
printf '{"name":"b","namespace":"team-a","binds":["/:/host"],"cmd":["x"]}' > $T/x.json; deny Ed apply -f $T/x.json && ok "binds refused" || ko "binds"
printf '{"name":"b","namespace":"team-a","priority":100,"cmd":["x"]}' > $T/x.json; deny Ed apply -f $T/x.json && ok "priority refused" || ko "priority"
printf '{"name":"b","namespace":"team-a","secrets":["K=dbpass"],"cmd":["x"]}' > $T/x.json; deny Ed apply -f $T/x.json && ok "a secret outside team-a-... refused" || ko "secret ref"
printf '{"name":"b","namespace":"team-a","volumes":["data:/data"],"cmd":["x"]}' > $T/x.json; deny Ed apply -f $T/x.json && ok "a volume outside team-a-... refused" || ko "vol ref"
printf '{"name":"b","namespace":"team-a","secrets":["K=team-a-db"],"volumes":["team-a-data:/data"],"cmd":["x"]}' > $T/x.json
echo s3cret | Ed secret set team-a-db >/dev/null 2>&1; Ed apply -f $T/x.json | grep -q '"applied":"b"' && ok "own secrets and volumes (team-a-...) allowed" || ko "own refs: $(Ed apply -f $T/x.json)"
echo x | deny Ed secret set dbpass && ok "cannot write a secret outside team-a-..." || ko "secret write"
deny Ed delete other && A get | grep -q '"pod":"other"' && ok "cannot delete another namespace's pod" || ko "delete other"
for c in "nodes" "secret list" "export" "events" "access list" "namespaces" "token list"; do deny Ed $c || ko "allowed: $c"; done; ok "cluster routes are 403 for a scoped token"
Ed delete app | grep -q '"deleted":"app"' && ok "edit token deletes in its namespace" || ko "delete own"
A access revoke dev-a >/dev/null; o=$(Ed get 2>&1); echo "$o" | grep -q "401\|Unauthorized\|wrong bearer" && ok "revoked token is refused" || ko "revoke: $o"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
