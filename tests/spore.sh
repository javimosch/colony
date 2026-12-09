#!/bin/sh
# M19 spike: runtime spore runs a job in its own KVM guest. Needs /dev/kvm, the
# spore binary and a kernel + initrd (COLONY_SPIKE_KERNEL / COLONY_SPIKE_INITRD);
# prints SKIP-as-PASS with a note when they are missing.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
K=${COLONY_SPIKE_KERNEL:-$HOME/.cache/colony-spike/x/boot/vmlinuz-6.8.0-151-generic}
I=${COLONY_SPIKE_INITRD:-$HOME/.cache/colony-spike/colony-initrd.gz}
export COLONY_SPORE=${COLONY_SPORE:-$HOME/ai/spore/build/spore}
if [ ! -r "$K" ] || [ ! -r "$I" ] || [ ! -x "$COLONY_SPORE" ] || [ ! -w /dev/kvm ]; then echo "skipped: no kernel/initrd/spore/kvm"; echo PASS; exit 0; fi
rm -rf -- /tmp/colony-tests/spore; mkdir -p /tmp/colony-tests/spore; export COLONY_HOME=/tmp/colony-tests/spore; unset COLONY_SERVER; T=$COLONY_HOME
trap 'kill $AG 2>/dev/null; for v in $(pgrep -f "/tmp/colony-tests/spore/"); do kill $v 2>/dev/null; done; sleep 0.5; rm -rf -- /tmp/colony-tests/spore' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*"; }
printf '{"name":"vm","kind":"job","runtime":"spore","kernel":"%s","initrd":"%s","mem":"256M","env":["WHO=colony"],"cmd":["sh","-c","echo hi-$WHO-from-$(uname -r)"],"backoff_limit":1}' $K $I > $T/a.json
printf '{"name":"vmbad","kind":"job","runtime":"spore","kernel":"%s","initrd":"%s","cmd":["sh","-c","exit 4"],"backoff_limit":1}' $K $I > $T/b.json
$C apply -f $T/a.json >/dev/null && $C apply -f $T/b.json >/dev/null
$C agent --interval 200 2>/dev/null & AG=$!
i=0; until st vm-0 | grep -q Succeeded && st vmbad-0 | grep -q Failed || [ $i -gt 110 ]; do sleep 0.2; i=$((i+1)); done
st vm-0 | grep -q '"state":"Succeeded"' && ok "VM job Succeeded" || ko "vm: $(st vm-0)"
grep -q "hi-colony-from-6.8.0-151-generic" $T/logs/vm-0.log && ok "ran in the guest kernel with env" || ko "log: $(tail -3 $T/logs/vm-0.log)"
st vmbad-0 | grep -q '"state":"Failed"' && ok "non-zero exit in the guest -> Failed" || ko "vmbad: $(st vmbad-0)"
printf '{"name":"x","runtime":"spore","kernel":"k","initrd":"i","cmd":["x"],"expose":80,"net":"host"}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "expose refused for spore (spike)" || ko "expose"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
