#!/bin/sh
# convert --kernel: what an image VM pod gets from a chart (no cluster, no VM):
# initContainers, shared emptyDirs with subPaths, /dev/shm, single-file and
# projected config/secret volumes, volume subPaths and size, securityContext,
# exec probes turned into port checks.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony; FX=$(cd "$(dirname "$0")" && pwd)/fixtures/vm-chart.yaml
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
O=$($C convert -f $FX --kernel /boot/k 2>/dev/null)
q() { echo "$O" | python3 -c "import json,sys; d=json.load(sys.stdin); p=[x for x in d['pods'] if x['name']=='db'][0]; print(($1))"; }
[ "$(q "p['runtime'], p['oci']")" = "('spore', 'example/db:1')" ] && ok "image container -> spore VM of its image" || ko "runtime: $(q p)"
[ "$(q "len(p['init']), 'STAGE' in p['init'][0], 'cp -r' in p['init'][0], p['init_images']")" = "(2, True, True, ['', 'busybox'])" ] && ok "initContainers kept in order with their env; one with another image records it" || ko "init: $(q "p.get('init'), p.get('init_images')")"
[ "$(q "sorted(p['empties'])")" = "['empty/app-dir:/opt/app', 'empty:/emptydir:i', 'shm:/dev/shm']" ] && ok "emptyDirs: subPaths share one volume, init-only mount marked :i, /tmp left to the guest, /dev/shm kept" || ko "empties: $(q "p.get('empties')")"
q "p['files']" | grep -q "'/opt/db/conf/my.cnf=config:cfg-my-cnf'" && ok "configMap subPath: one file at the mount path" || ko "subPath file: $(q "p.get('files')")"
q "p['files']" | grep -q "'/secrets/password=secret:sec-password'" && q "p['files']" | grep -q "'/secrets/conf/my.cnf=config:cfg-my-cnf'" && ok "projected: secret and configMap items in one directory" || ko "projected: $(q "p.get('files')")"
[ "$(q "p.get('exec_files')")" = "['/scripts/run.sh']" ] && ok "defaultMode 0755: executable" || ko "exec: $(q "p.get('exec_files')")"
[ "$(q "p['volumes'], p.get('volume_mib'), 'volume_sizes' in p")" = "(['data/db:/var/lib/db'], 2048, False)" ] && ok "volume subPath kept, claim size -> volume_mib" || ko "volumes: $(q "p.get('volumes'), p.get('volume_mib')")"
[ "$(q "p.get('run_as_user'), p.get('run_as_group'), p.get('fs_group')")" = "(1001, 1001, 1001)" ] && ok "securityContext: container runAsUser wins over the pod's, fsGroup from the pod" || ko "security: $(q p)"
q "p['probe'][2]" | grep -q "telnet://127.0.0.1:\$EPORT" && [ "$(q "p['exec_probes']")" = "[\"live='/health.sh'\"]" ] && ok "exec probe runs in the guest (exec channel)" || ko "probe: $(q "p.get('probe')")"
[ "$(q "p.get('probe_delay_ms')")" = 30000 ] && ok "liveness initialDelaySeconds kept" || ko "delay: $(q "p.get('probe_delay_ms')")"
O2=$($C convert -f $FX 2>/dev/null)
echo "$O2" | grep -q "initContainers dropped" && ! echo "$O2" | grep -q '"empties"' && ok "without --kernel: jail pod, initContainers dropped with a note" || ko "no kernel"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
