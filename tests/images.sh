#!/bin/sh
# M4: an image tarball is unpacked once, mounted read-only at /app, verified by sha256.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG $HP 2>/dev/null; sleep 0.3; pkill -f "colony-itest-$$"; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
mkdir $T/app && printf 'echo "hello from $(pwd) v1"; touch /app/x 2>/dev/null && echo WRITABLE; exec sleep 300 # colony-itest-%s\n' $$ > $T/app/run.sh
tar -czf $T/app.tgz -C $T/app . ; SHA=$(sha256sum $T/app.tgz | cut -c1-64)
printf '{"name":"img","cmd":["sh","run.sh"],"image":"%s/app.tgz"}' $T > $T/p.json
$C apply -f $T/p.json >/dev/null
$C agent --interval 100 2>/dev/null & AG=$!
i=0; until grep -q "hello" $T/logs/img-0.log 2>/dev/null || [ $i -gt 40 ]; do sleep 0.1; i=$((i+1)); done
grep -q "hello from /app v1" $T/logs/img-0.log && ok "image mounted at /app as workdir" || ko "image run: $(cat $T/logs/img-0.log 2>&1)"
grep -q WRITABLE $T/logs/img-0.log && ko "image is read-only" || ok "image is read-only"
[ -d "$T/images/$SHA" ] && ok "unpacked under its sha256" || ko "content-addressed dir"
# URL image with wrong sha -> reason, not a crash
PORT=$("$(dirname "$0")/freeport"); python3 -m http.server $PORT --bind 127.0.0.1 --directory $T >/dev/null 2>&1 & HP=$!
sleep 0.5
printf '{"name":"bad","cmd":["sh","run.sh"],"image":"http://127.0.0.1:%s/app.tgz","image_sha256":"%064d"}' $PORT 0 > $T/b.json
$C apply -f $T/b.json >/dev/null; sleep 1.5
$C get | grep -q '"name":"bad-0"[^}]*"state":"Pending"[^}]*"reason":"image sha256 mismatch' && ok "sha mismatch reported as reason" || ko "sha mismatch: $($C get)"
printf '{"name":"good","cmd":["sh","run.sh"],"image":"http://127.0.0.1:%s/app.tgz","image_sha256":"%s"}' $PORT $SHA > $T/g.json
$C apply -f $T/g.json >/dev/null; sleep 1.5
$C get | grep -q '"name":"good-0"[^}]*"state":"Running"' && ok "URL image with right sha runs" || ko "URL image: $($C get)"
printf '{"name":"u","cmd":["x"],"image":"http://h/a.tgz"}' > $T/u.json
$C apply -f $T/u.json >/dev/null 2>&1; [ $? = 85 ] && ok "URL without sha refused (85)" || ko "URL without sha"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
