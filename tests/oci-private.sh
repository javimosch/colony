#!/bin/sh
# Private registries and several volumes for oci pods.
# - colony registry set/list/delete; the login stays out of argv and logs
# - a Bearer registry whose token needs the login, and a Basic-auth registry
# - a missing login gives a reason that names the fix
# - cluster: the server sends a node the login for its pod's registry
# - an oci pod with three volumes (one read-only) mounted at their paths
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony; TD=$(cd "$(dirname "$0")" && pwd)
K=${COLONY_SPIKE_KERNEL:-$HOME/.cache/colony-spike/x/boot/vmlinuz-6.8.0-151-generic}
export COLONY_SPORE=${COLONY_SPORE:-$HOME/ai/spore/build/spore}
if [ ! -r "$K" ] || [ ! -x "$COLONY_SPORE" ] || [ ! -w /dev/kvm ] || ! command -v python3 >/dev/null || ! command -v mkfs.ext4 >/dev/null || ! command -v debugfs >/dev/null; then echo "skipped: no kernel/spore/kvm/python3/mkfs.ext4/debugfs"; echo PASS; exit 0; fi
rm -rf -- /tmp/colony-tests/oci-private; mkdir -p /tmp/colony-tests/oci-private; T=/tmp/colony-tests/oci-private; export COLONY_HOME=$T/l; unset COLONY_SERVER
RP=$("$(dirname "$0")/freeport"); BP=$(( RP + 1 )); PORT=$(( RP + 2 ))
python3 $TD/fake-registry.py $RP & R1=$!
python3 $TD/fake-registry.py $BP basic & R2=$!
PIDS=""
trap 'kill $R1 $R2 $AG $PIDS 2>/dev/null; for v in $(pgrep -f "/tmp/colony-tests/oci-private/"); do kill $v 2>/dev/null; done; sleep 0.5; rm -rf -- /tmp/colony-tests/oci-private' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 120 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*"; }
waitfor 'curl -s -m 1 -o /dev/null http://127.0.0.1:$RP/stats && curl -s -m 1 -o /dev/null http://127.0.0.1:$BP/'
PRIV=127.0.0.1:$RP/priv/app:v1; BAS=127.0.0.1:$BP/test/app:v1
r=$($C pull $PRIV 2>&1); [ $? = 100 ] && echo "$r" | grep -q "colony registry set 127.0.0.1:$RP" && ok "no login: the error names the fix" || ko "no login: $r"
printf 'u1:p1' | $C registry set 127.0.0.1:$RP >/dev/null && printf 'u1:p1' | $C registry set 127.0.0.1:$BP >/dev/null || ko "registry set"
[ "$($C registry list | grep -o '"host"' | wc -l)" = 2 ] && ! $C registry list | grep -q p1 && ok "registry list shows hosts and users, no passwords" || ko "list: $($C registry list)"
[ "$($C secret list)" = "[]" ] && ok "logins are not listed as secrets" || ko "secret list: $($C secret list)"
$C pull $PRIV >/dev/null 2>&1 && ok "private image pulled with a Bearer token from the login" || ko "bearer pull: $($C pull $PRIV 2>&1)"
$C pull $BAS >/dev/null 2>&1 && ok "image pulled from a Basic-auth registry" || ko "basic pull: $($C pull $BAS 2>&1)"
[ -z "$(find $T/l/oci/img -type f ! -name initrd.gz ! -name busybox -exec grep -la -e 'u1:p1' -e 'dTE6cDE' {} +)" ] && [ -z "$(find $T/l/oci/img -name auth)" ] && ok "no login or auth header left in the image dirs" || ko "login left on disk"
printf 'u1:wrong' | $C registry set 127.0.0.1:$BP >/dev/null; d=$(ls -d $T/l/oci/img/* | head -1)
r=$($C pull 127.0.0.1:$BP/test/app:other 2>&1); [ $? = 100 ] && ok "a wrong login fails the pull" || ko "wrong login: $r"
$C registry delete 127.0.0.1:$BP >/dev/null && [ "$($C registry list | grep -o '"host"' | wc -l)" = 1 ] && ok "registry delete" || ko "delete"
# three volumes, one read-only (filled first through a writer pod)
cat > $T/w.json <<J
{"name":"w","kind":"job","runtime":"spore","kernel":"$K","oci":"$PRIV","volumes":["va:/a","vb:/b","vc:/c"],"volume_mib":32,
 "cmd":["/bin/sh","-c","echo A > /a/f; echo B > /b/f; echo C > /c/f; echo WROTE"],"backoff_limit":1}
J
$C apply -f $T/w.json >/dev/null || ko "apply w"
$C agent --interval 200 2>/dev/null & AG=$!
waitfor 'st w-0 | grep -q Succeeded' && grep -q WROTE $T/l/logs/w-0.log && ok "pod with three volumes ran" || ko "w: $(st w-0) $(grep -a colony: $T/l/logs/w-0.log)"
[ "$(debugfs -R 'cat /f' $T/l/volumes/va.img 2>/dev/null)$(debugfs -R 'cat /f' $T/l/volumes/vb.img 2>/dev/null)$(debugfs -R 'cat /f' $T/l/volumes/vc.img 2>/dev/null)" = ABC ] && ok "each volume got its own file (va=A vb=B vc=C)" || ko "disk contents"
cat > $T/r.json <<J
{"name":"r","kind":"job","runtime":"spore","kernel":"$K","oci":"$PRIV","volumes":["vc:/c:ro","va:/a"],
 "cmd":["/bin/sh","-c","cat /c/f /a/f; echo x > /c/g 2>/dev/null && echo C-WRITABLE || echo C-READONLY"],"backoff_limit":1}
J
$C apply -f $T/r.json >/dev/null
waitfor 'st r-0 | grep -q Succeeded' && grep -q C-READONLY $T/l/logs/r-0.log && grep -q '^C' $T/l/logs/r-0.log && ok "volumes by name in another order, one read-only" || ko "r: $(tail -4 $T/l/logs/r-0.log)"
kill $AG; AG=""
printf '{"name":"v5","runtime":"spore","kernel":"%s","oci":"x:1","volumes":["a:/a","b:/b","c:/c","d:/d","e:/e"]}' $K > $T/b.json
$C apply -f $T/b.json >/dev/null 2>&1; [ $? = 85 ] && ok "five volumes refused" || ko "five accepted"
# cluster: the node receives the login it needs
export COLONY_TOKEN=p-$$ COLONY_SERVER=http://127.0.0.1:$PORT
COLONY_HOME=$T/s $C serve --port $PORT 2>/dev/null & PIDS="$PIDS $!"; sleep 0.4
printf 'u1:p1' | $C registry set 127.0.0.1:$RP >/dev/null
COLONY_HOME=$T/n $C node --name n1 --interval 200 2>/dev/null & PIDS="$PIDS $!"
printf '{"name":"cj","kind":"job","runtime":"spore","kernel":"%s","oci":"%s","cmd":["/bin/sh","-c","echo CLUSTER-PRIV"],"backoff_limit":1}' $K $PRIV > $T/c.json; $C apply -f $T/c.json >/dev/null
waitfor 'grep -q CLUSTER-PRIV $T/n/logs/cj-0.log 2>/dev/null' && ok "cluster node pulled the private image with the login from the server" || ko "cluster: $($C get)"
[ "$(ls $T/n/secrets | grep -c '^reg\.')" = 1 ] && ok "the node holds only that registry's login" || ko "node logins: $(ls $T/n/secrets)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
