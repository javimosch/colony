#!/bin/sh
# M18: feedback never fails the caller; update verifies, smoke-tests, swaps, keeps .bak; install/uninstall.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); HP=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $HP 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
FEEDBACK_RELAY=off $C feedback "hi" -kind idea | grep -q '"ok":true,"data":{"id":"[0-9a-f]\{32\}","stored":0,"relayed":0}' && ok "feedback with relay off" || ko "feedback off"
FEEDBACK_RELAY=http://127.0.0.1:9 $C feedback "hi" 2>/dev/null; [ $? = 0 ] && ok "unreachable relay does not fail the caller" || ko "feedback failed caller"
$C feedback >/dev/null 2>&1; [ $? = 80 ] && ok "empty feedback -> 80" || ko "empty feedback"
# a release dir with the current build; an "old" binary to update
mkdir -p $T/rel $T/bin; cp $C $T/rel/colony-linux-amd64; (cd $T/rel && sha256sum colony-linux-amd64 > SHA256SUMS.txt)
cp $C $T/bin/colony; printf 'x' >> $T/bin/colony
HPORT=$("$(dirname "$0")/freeport"); python3 -m http.server $HPORT --bind 127.0.0.1 --directory $T/rel >/dev/null 2>&1 & HP=$!; sleep 0.5
export COLONY_UPDATE_URL=http://127.0.0.1:$HPORT
$T/bin/colony update --check >/dev/null; [ $? = 5 ] && ok "--check: update available (5)" || ko "check"
$T/bin/colony update | grep -q '"updated":true' && ok "update swaps" || ko "update"
cmp -s $T/bin/colony $C && ok "new binary in place" || ko "not swapped"
[ -f $T/bin/colony.bak ] && ok ".bak kept" || ko "no bak"
$T/bin/colony update | grep -q '"updated":false' && ok "up to date is a no-op" || ko "noop"
printf 'garbage' > $T/rel/colony-linux-amd64
$T/bin/colony update --force >/dev/null 2>&1; [ $? = 100 ] && cmp -s $T/bin/colony $C && ok "hash mismatch refused, binary intact" || ko "bad download"
$C install --prefix $T/p | grep -q "\"installed\":\"$T/p/colony\"" && [ -x $T/p/colony ] && ok "install" || ko "install"
$C install --prefix $T/p >/dev/null && ok "install is idempotent" || ko "install twice"
$C uninstall --prefix $T/p | grep -q '"removed":true' && $C uninstall --prefix $T/p | grep -q '"removed":false' && ok "uninstall, then no-op" || ko "uninstall"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
