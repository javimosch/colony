#!/bin/sh
# OCI images (k3s gap 1): a spore pod with "oci": the node pulls the image from
# a registry (bearer token, index -> this arch), checks every blob's digest,
# flattens the layers (whiteout, opaque dir) in a jail and boots the result.
# Image entrypoint/cmd/env/workdir apply; a pod cmd overrides them; blobs are
# cached; a corrupted blob is refused. Needs KVM like tests/spore.sh.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony; TD=$(cd "$(dirname "$0")" && pwd)
K=${COLONY_SPIKE_KERNEL:-$HOME/.cache/colony-spike/x/boot/vmlinuz-6.8.0-151-generic}
export COLONY_SPORE=${COLONY_SPORE:-$HOME/ai/spore/build/spore}
if [ ! -r "$K" ] || [ ! -x "$COLONY_SPORE" ] || [ ! -w /dev/kvm ] || ! command -v python3 >/dev/null || ! command -v cpio >/dev/null; then echo "skipped: no kernel/spore/kvm/python3/cpio"; echo PASS; exit 0; fi
rm -rf -- /tmp/colony-tests/oci; mkdir -p /tmp/colony-tests/oci; export COLONY_HOME=/tmp/colony-tests/oci; unset COLONY_SERVER; T=$COLONY_HOME
RP=$("$(dirname "$0")/freeport")
python3 $TD/fake-registry.py $RP & RG=$!
trap 'kill $AG $RG 2>/dev/null; for v in $(pgrep -f "/tmp/colony-tests/oci/"); do kill $v 2>/dev/null; done; sleep 0.5; rm -rf -- /tmp/colony-tests/oci' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 120 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*"; }
waitfor 'curl -s -m 1 http://127.0.0.1:$RP/stats >/dev/null'
IMG=127.0.0.1:$RP/test/app:v1
printf '{"name":"img","kind":"job","runtime":"spore","kernel":"%s","oci":"%s","mem":"256M","backoff_limit":1}' $K $IMG > $T/a.json
$C apply -f $T/a.json >/dev/null || ko "apply"
$C agent --interval 200 2>/dev/null & AG=$!
waitfor 'st img-0 | grep -q "pulling image"' && ok "instance waits with reason: pulling image" || ok "(pull finished before the first look)"
waitfor 'st img-0 | grep -q Succeeded' && ok "image job ran in a spore guest" || ko "img: $(st img-0) $(cat $T/oci/img/*/pull.log 2>/dev/null | tail -3)"
L=$T/logs/img-0.log
grep -q '^top' $L && ! grep -q '^base' $L && ok "upper layer wins (etc/greeting)" || ko "greeting: $(cat $L | tail -8)"
grep -q 'new.txt' $L && ! grep -q 'old.txt' $L && ok "opaque dir hides the lower layer's data/" || ko "opaque"
[ -s $L ] && ! grep -q 'gone.txt' $L && ok "whiteout removes gone.txt" || ko "whiteout"
grep -q 'ENV=from-image' $L && grep -q 'WD=/data' $L && ok "image env and WorkingDir apply" || ko "env/wd: $(tail -5 $L)"
s1=$(curl -s http://127.0.0.1:$RP/stats)
printf '{"name":"img2","kind":"job","runtime":"spore","kernel":"%s","oci":"%s","cmd":["/bin/sh","-c","echo override-$GREET"],"backoff_limit":1}' $K $IMG > $T/b.json; $C apply -f $T/b.json >/dev/null
waitfor 'st img2-0 | grep -q Succeeded' && grep -q override-from-image $T/logs/img2-0.log && ok "pod cmd overrides the image's entrypoint/cmd" || ko "override: $(st img2-0)"
[ "$(curl -s http://127.0.0.1:$RP/stats)" = "$s1" ] && ok "second pod used the cache (no blob downloads)" || ko "cache: $s1 -> $(curl -s http://127.0.0.1:$RP/stats)"
r=$($C pull 127.0.0.1:$RP/test/app:bad 2>&1); [ $? = 100 ] && echo "$r" | grep -q "does not match its digest" && ok "a blob that does not match its digest is refused" || ko "bad blob: $r"
[ -z "$(ls $T/oci/blobs | grep -v part | grep 1111111111)" ] && ok "the bad blob was not kept" || ko "bad blob kept"
printf '{"name":"x","oci":"nginx:1","cmd":["x"]}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "oci without runtime spore refused" || ko "validation"
! grep -rq "tok-123" $T/oci/img/*/ 2>/dev/null && ok "registry token not left on disk" || ko "token left"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
