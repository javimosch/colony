#!/bin/sh
# Two services that call each other: portier (SSO broker) and machin-idp (OIDC
# provider), each with its own secrets and volume. portier reaches machin-idp
# through the address colony gives it (COLONY_SVC_IDP). A full login runs with
# curl: portier -> idp headless login -> portier callback, where portier
# exchanges the code with idp server-to-server -> one-time code -> identity.
# Also shows the start-order rule: service addresses are set when a pod starts.
# Skips without PORTIER_BIN / IDP_BIN.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
PB=${PORTIER_BIN:-$HOME/ai/portier/portier}; IB=${IDP_BIN:-$HOME/ai/machin-idp/machin-idp}
{ [ -x "$PB" ] && [ -x "$IB" ]; } || { echo "skipped: no portier/machin-idp binary"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 30000 + $$ % 3000 * 4 )); PS=$("$(dirname "$0")/freeport"); IS=$(( PS + 7 ))
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "$T/" 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
ready() { [ "$($C get | grep -o "\"name\":\"$1-0\"[^}]*\"ready\":true" | wc -l)" -eq 1 ]; }
loc() { curl -s -m 3 -o /dev/null -w '%{redirect_url}' "$@"; }
mkdir -p $T/pb $T/ib && cp "$PB" $T/pb/portier && cp "$IB" $T/ib/machin-idp
openssl rand -hex 32 | tr -d '\n' | $C secret set idp-seed >/dev/null
openssl rand -hex 32 | tr -d '\n' | $C secret set portier-state >/dev/null
openssl rand -hex 32 | tr -d '\n' | $C secret set portier-kek >/dev/null
printf '{"name":"idp","cmd":["/ib/machin-idp","serve"],"binds":["%s/ib:/ib:ro"],"volumes":["idpdata:/data"],"env":["IDP_DB=/data/idp.db","IDP_PUBLIC_URL=http://127.0.0.1:%s"],"secrets":["IDP_ED25519_SEED=idp-seed"],"net":"host","expose":%s,"probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/.well-known/openid-configuration"]}' $T $IS $IS > $T/idp.json
printf '{"name":"portier","cmd":["/pb/portier","serve"],"binds":["%s/pb:/pb:ro"],"volumes":["pdata:/data"],"env":["PORTIER_DB=/data/portier.db","PORTIER_PUBLIC_URL=http://127.0.0.1:%s"],"secrets":["PORTIER_SECRET=portier-state","PORTIER_KEK=portier-kek"],"net":"host","expose":%s,"probe_every_ms":300,"ready":["sh","-c","curl -s -m 1 -o /dev/null http://127.0.0.1:$PORT/"]}' $T $PS $PS > $T/portier.json
$C agent --interval 200 2>$T/agent.err & AG=$!
# wrong order first: portier starts before idp exists, so it has no address for it
$C apply -f $T/portier.json >/dev/null; waitfor 'ready portier' || ko "portier ready: $($C get)"
penv() { tr '\0' '\n' < /proc/$(pgrep -n -f "^/pb/portier serve")/environ | sed -n 's/^COLONY_SVC_IDP=//p'; }
[ -z "$(penv)" ] && ok "portier started before idp has no COLONY_SVC_IDP (addresses are set at start)" || ko "unexpected COLONY_SVC_IDP=$(penv)"
$C apply -f $T/idp.json >/dev/null; waitfor 'ready idp' && ok "idp ready" || ko "idp ready: $($C get)"
old=$(pgrep -n -f "^/pb/portier serve"); kill -9 $old
waitfor 'n=$(pgrep -n -f "^/pb/portier serve"); [ -n "$n" ] && [ "$n" != "$old" ] && ready portier'
SVC=$(penv); [ "$SVC" = "127.0.0.1:$IS" ] && ok "after a restart portier has COLONY_SVC_IDP=$SVC" || ko "COLONY_SVC_IDP=[$SVC]"
I=http://127.0.0.1:$IS; P=http://127.0.0.1:$PS
curl -sf -m 3 -XPOST $I/v1/accounts -d '{"handle":"agent7@example.com","password":"correct-horse-battery","kind":"agent"}' >/dev/null || ko "idp account"
cl=$(curl -sf -m 3 -XPOST $I/v1/clients -d "{\"name\":\"portier\",\"redirect_uris\":\"$P/cb/idp\"}")
CID=$(echo "$cl" | sed -n 's/.*"client_id":"\([^"]*\)".*/\1/p'); CSEC=$(echo "$cl" | sed -n 's/.*"client_secret":"\([^"]*\)".*/\1/p')
[ -n "$CID" ] && ok "idp client registered for portier" || ko "client: $cl"
app=$(curl -sf -m 3 -XPOST $P/v1/apps -d '{"name":"demo app","redirect_uris":"http://app.test/done"}')
AID=$(echo "$app" | sed -n 's/.*"app_id":"\([^"]*\)".*/\1/p'); ASEC=$(echo "$app" | sed -n 's/.*"app_secret":"\([^"]*\)".*/\1/p')
# browser-facing authorize URL on idp's service port; token + userinfo through COLONY_SVC_IDP (portier -> idp)
curl -sf -m 3 -XPOST $P/v1/apps/provider -H "Authorization: Bearer $ASEC" -d "{\"kind\":\"oidc\",\"name\":\"idp\",\"client_id\":\"$CID\",\"client_secret\":\"$CSEC\",\"authorize_url\":\"$I/authorize\",\"token_url\":\"http://$SVC/token\",\"userinfo_url\":\"http://$SVC/userinfo\",\"scope\":\"openid email\"}" | grep -q '"ok":1' && ok "portier app + oidc provider (token via COLONY_SVC_IDP)" || ko "provider"
L1=$(loc "$P/auth/$AID/idp?redirect_uri=http://app.test/done&state=s1")
case "$L1" in $I/authorize*) ok "portier redirects to idp";; *) ko "step 1: [$L1]";; esac
L2=$(loc -u 'agent7@example.com:correct-horse-battery' "$L1")
case "$L2" in $P/cb/idp*code=*) ok "idp headless login returns to portier with a code";; *) ko "step 2: [$L2]";; esac
L3=$(loc "$L2")
case "$L3" in http://app.test/done*code=*state=s1*|http://app.test/done*state=s1*code=*) ok "portier exchanged the code with idp server-to-server, back to the app";; *) ko "step 3: [$L3] $(tail -2 $T/logs/portier-0.log)";; esac
PC=$(echo "$L3" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p')
curl -sf -m 3 -XPOST $P/v1/token -H "Authorization: Bearer $ASEC" -d "{\"code\":\"$PC\"}" | grep -q 'agent7@example.com' && ok "identity agent7@example.com from the one-time code" || ko "token exchange"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; tail -3 $T/agent.err; tail -3 $T/logs/idp-0.log; exit 1; }
