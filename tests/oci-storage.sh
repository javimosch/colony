#!/bin/sh
# Storage for oci pods: one volume as an ext4 disk kept across VM boots,
# secrets as env and config/secret files delivered in an appended initrd
# archive (never on the kernel command line), and a clean stop: colony stop
# asks the guest to stop the app, sync and unmount. Needs KVM like tests/oci.sh.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony; TD=$(cd "$(dirname "$0")" && pwd)
K=${COLONY_SPIKE_KERNEL:-$HOME/.cache/colony-spike/x/boot/vmlinuz-6.8.0-151-generic}
export COLONY_SPORE=${COLONY_SPORE:-$HOME/ai/spore/build/spore}
if [ ! -r "$K" ] || [ ! -x "$COLONY_SPORE" ] || [ ! -w /dev/kvm ] || ! command -v python3 >/dev/null || ! command -v mkfs.ext4 >/dev/null || ! command -v debugfs >/dev/null; then echo "skipped: no kernel/spore/kvm/python3/mkfs.ext4/debugfs"; echo PASS; exit 0; fi
rm -rf -- /tmp/colony-tests/oci-storage; mkdir -p /tmp/colony-tests/oci-storage; export COLONY_HOME=/tmp/colony-tests/oci-storage; unset COLONY_SERVER; T=$COLONY_HOME
RP=$("$(dirname "$0")/freeport")
python3 $TD/fake-registry.py $RP & RG=$!
trap 'kill $AG $RG 2>/dev/null; for v in $(pgrep -f "/tmp/colony-tests/oci-storage/"); do kill $v 2>/dev/null; done; sleep 0.5; rm -rf -- /tmp/colony-tests/oci-storage' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 120 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*"; }
waitfor 'curl -s -m 1 http://127.0.0.1:$RP/stats >/dev/null'
IMG=127.0.0.1:$RP/test/app:v1
SV=sv-$$-quartz
printf %s "$SV" | $C secret set token-x >/dev/null
printf 'mode = vm\n' | $C config set app-conf >/dev/null
cat > $T/j.json <<J
{"name":"count","kind":"job","every_s":1,"runtime":"spore","kernel":"$K","oci":"$IMG","volumes":["vdata:/data"],"volume_mib":64,
 "secrets":["TOKEN=token-x"],"files":["/conf/app.conf=config:app-conf","/creds/t=secret:token-x"],
 "cmd":["/bin/sh","-c","n=\$(cat /data/n 2>/dev/null || echo 0); n=\$((n+1)); echo \$n > /data/n; echo RUN-\$n; [ -n \"\$TOKEN\" ] && [ \"\$TOKEN\" = \"\$(cat /creds/t)\" ] && echo TOKEN-OK-\$TOKEN; [ -s /creds/t ] && echo FILE-OK; cat /conf/app.conf"],"backoff_limit":2}
J
$C apply -f $T/j.json >/dev/null || ko "apply job"
$C agent --interval 200 2>/dev/null & AG=$!
waitfor 'pgrep -fa "colony.vols=.*$T/" >> $T/cmdlines; pgrep -fa "$T/.*colony.vols=" >> $T/cmdlines; grep -q RUN-2 $T/logs/count-0.log 2>/dev/null' && ok "volume kept across VM boots (RUN-2 read RUN-1's count)" || ko "volume: $(st count-0) $(grep -a -E 'RUN|colony:' $T/logs/count-0.log | tail -3)"
grep -q "TOKEN-OK-$SV" $T/logs/count-0.log && ok "secret arrives as env (equal to the file)" || ko "secret env"
grep -q FILE-OK $T/logs/count-0.log && grep -q 'mode = vm' $T/logs/count-0.log && ok "secret and config files mounted" || ko "files"
[ "$(stat -c %a $T/volumes/vdata.img)" = 600 ] && ok "volume disk is owner-only" || ko "disk mode"
printf '%s\n' "$SV" > $T/pat
sed -n 's/.*colony\.cmd=\([A-Za-z0-9+\/=]*\).*/\1/p' $T/cmdlines | sort -u | while read -r b; do echo "$b" | base64 -d; echo; done > $T/decoded
[ -s $T/cmdlines ] && ! grep -q "colony\.cmd=" $T/cmdlines && ! grep -qaF -f $T/pat $T/cmdlines && ok "secret not in any captured guest command line (the command itself travels in the owner-only initrd)" || ko "secret on a command line"
$C delete count >/dev/null; waitfor '! pgrep -f "$T/volumes/vdata.img" >/dev/null'
# a service with a volume: colony stop -> TERM in the guest, sync, unmount
cat > $T/s.json <<J
{"name":"svc","runtime":"spore","kernel":"$K","oci":"$IMG","volumes":["vsvc:/data"],"volume_mib":64,
 "cmd":["/bin/sh","-c","trap 'echo bye > /data/bye; sync; echo GOT-TERM; exit 0' TERM; echo up > /data/up; echo SVC-UP; while :; do sleep 0.2; done"]}
J
$C apply -f $T/s.json >/dev/null
waitfor 'grep -q SVC-UP $T/logs/svc-0.log 2>/dev/null' || ko "svc did not start: $(st svc-0)"
$C delete svc >/dev/null
waitfor '! pgrep -f "$T/volumes/vsvc.img" >/dev/null'
grep -q GOT-TERM $T/logs/svc-0.log && grep -q "COLONY-EXIT 0" $T/logs/svc-0.log && ok "colony stop reached the app in the guest (clean exit)" || ko "stop: $(tail -4 $T/logs/svc-0.log)"
[ "$(debugfs -R 'cat /bye' $T/volumes/vsvc.img 2>/dev/null)" = bye ] && ok "data written during stop is on the disk" || ko "bye missing"
e2fsck -fn $T/volumes/vsvc.img >/dev/null 2>&1 && ok "disk is clean after the stop (e2fsck)" || ko "e2fsck: $(e2fsck -fn $T/volumes/vsvc.img 2>&1 | tail -2)"
for bad in '"volumes":["a:/a","b:/b","c:/c","d:/d","e:/e"]' '"volumes":["a:/a"],"replicas":2' '"volume_mib":5'; do
  printf '{"name":"b","runtime":"spore","kernel":"%s","oci":"x:1",%s}' $K "$bad" > $T/b.json
  $C apply -f $T/b.json >/dev/null 2>&1; [ $? = 85 ] || ko "accepted $bad"
done; ok "five volumes, volume with 2 replicas, volume_mib alone: refused"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
