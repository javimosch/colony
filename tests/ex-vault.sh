#!/bin/sh
# machin-vault backs up another pod's volume: a grange service owns gdata; a
# scheduled job (kind: job, every_s) mounts gdata read-only and keeps encrypted
# backups in its own volume. The encryption password is a colony secret,
# rendered into the jail's private /tmp, never into a volume. Checks: artifacts
# appear on schedule, an unchanged source is deduplicated, the artifact holds no
# plain text, and a restore into a fresh directory has every document.
# Skips without VAULT_BIN / GRANGE_BIN.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
VB=${VAULT_BIN:-$HOME/ai/machin-vault/machin-vault}; G=${GRANGE_BIN:-$HOME/ai/grange/grange}
{ [ -x "$VB" ] && [ -x "$G" ]; } || { echo "skipped: no machin-vault/grange binary"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 30000 + $$ % 3000 * 4 )); SP=$("$(dirname "$0")/freeport")
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "$T/" 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
arts() { ls $T/volumes/vstore/grange-data 2>/dev/null | grep -v '\.json$' | wc -l; }
mkdir -p $T/gb $T/vb && cp "$G" $T/gb/grange && cp "$VB" $T/vb/machin-vault
TK=$(openssl rand -hex 24); printf %s "$TK" | $C secret set grange-token >/dev/null
PW=$(openssl rand -hex 24); printf %s "$PW" | $C secret set vault-pw >/dev/null
printf '{"name":"grange","cmd":["sh","-c","exec /gb/grange serve --db /data/db --port $PORT"],"binds":["%s/gb:/gb:ro"],"volumes":["gdata:/data"],"secrets":["GRANGE_TOKEN=grange-token"],"env":["GRANGE_TELEMETRY=off"],"net":"host","expose":%s,"probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/health"]}' $T $SP > $T/g.json
cat > $T/v.json <<J
{"name":"backup","kind":"job","every_s":3,"cmd":["sh","-c","printf '{\"store\":\"/store\",\"encrypt_password\":\"%s\",\"targets\":[{\"name\":\"grange-data\",\"kind\":\"custom\",\"ext\":\"tar\",\"command\":\"tar -C /src --sort=name -cf - .\",\"restore\":\"tar -C /src -xf -\",\"retention\":5}]}' \"\$VAULT_PW\" > /tmp/vault.json && exec /vb/machin-vault -c /tmp/vault.json backup"],"binds":["$T/vb:/vb:ro"],"volumes":["gdata:/src:ro","vstore:/store"],"secrets":["VAULT_PW=vault-pw"],"env":["MACHIN_VAULT_TELEMETRY=0"]}
J
$C apply -f $T/g.json >/dev/null || ko "apply grange"
$C agent --interval 200 2>$T/agent.err & AG=$!
waitfor '$C get | grep -q "\"ready\":true"' && ok "grange ready" || ko "grange: $($C get)"
U=http://127.0.0.1:$SP; H="Authorization: Bearer $TK"
for n in $(seq 1 40); do curl -sf -m 2 -XPOST $U/put -H "$H" -d "{\"doc\":{\"n\":$n,\"note\":\"vaultcanary\"}}" >/dev/null; done
$C apply -f $T/v.json >/dev/null && ok "backup job applied (shares gdata read-only)" || ko "apply backup: $($C apply -f $T/v.json 2>&1)"
waitfor '[ "$(arts)" -ge 1 ]' && ok "first backup artifact written" || ko "no artifact: $(tail -3 $T/logs/backup-0.log)"
sleep 7; [ "$(arts)" -eq 1 ] && ok "two more runs on an unchanged source: deduplicated (still 1 artifact)" || ko "dedup: $(arts) artifacts"
$C get | grep -o '"name":"backup-0"[^}]*"runs":[0-9]*' | grep -qE '"runs":([2-9]|[1-9][0-9])' && ok "job ran on schedule ($($C get | grep -o '"name":"backup-0"[^}]*' | grep -o '"runs":[0-9]*'))" || ko "runs: $($C get | grep -o '"name":"backup-0"[^}]*')"
for n in $(seq 41 50); do curl -sf -m 2 -XPOST $U/put -H "$H" -d "{\"doc\":{\"n\":$n,\"note\":\"vaultcanary\"}}" >/dev/null; done
waitfor '[ "$(arts)" -ge 2 ]' && ok "new writes: next run makes a second artifact" || ko "no second artifact ($(arts))"
# a run may have started during the writes: let one more run (every 3 s) see them all
sleep 4
! grep -rqa vaultcanary $T/volumes/vstore/ && ok "artifacts hold no plain text (encrypted)" || ko "plain text found in the store"
! grep -rqa "$PW" $T/volumes/ $T/logs/ && ok "encryption password not in any volume or log" || ko "password leaked to disk"
# restore the newest artifact on the host, into a fresh directory, and count
printf '{"store":"%s","encrypt_password":"%s","targets":[{"name":"grange-data","kind":"custom","ext":"tar","command":"true","restore":"true"}]}' $T/volumes/vstore "$PW" > $T/host-vault.json
chmod 600 $T/host-vault.json; mkdir -p $T/rec $T/restored
MACHIN_VAULT_TELEMETRY=0 $T/vb/machin-vault -c $T/host-vault.json unpack grange-data --to $T/rec > $T/unpack.out 2>&1 || ko "unpack: $(cat $T/unpack.out)"
tar -C $T/restored -xf "$(ls $T/rec/* | head -1)" 2>/dev/null
c=$($T/gb/grange count --db $T/restored/db 2>/dev/null | sed -n 's/.*"count":\([0-9]*\).*/\1/p')
[ "${c:-0}" -eq 50 ] && ok "restored copy has all 50 documents" || ko "restored count [$c] ($(cat $T/unpack.out | head -c 200))"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; tail -3 $T/agent.err; tail -5 $T/logs/backup-0.log; exit 1; }
