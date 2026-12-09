#!/bin/sh
# nginx inside spore KVM guests, as a colony service: 2 replicas, readiness
# through the reverse relay, round-robin from the service port. Skips (PASS)
# without /dev/kvm, spore, the kernel or the nginx initrd.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
K=${COLONY_SPIKE_KERNEL:-$HOME/.cache/colony-spike/x/boot/vmlinuz-6.8.0-151-generic}
I=${COLONY_NGINX_INITRD:-$HOME/.cache/colony-nginx/nginx-initrd.gz}
export COLONY_SPORE=${COLONY_SPORE:-$HOME/ai/spore/build/spore}
if [ ! -r "$K" ] || [ ! -r "$I" ] || [ ! -x "$COLONY_SPORE" ] || [ ! -w /dev/kvm ]; then echo "skipped: no kernel/initrd/spore/kvm"; echo PASS; exit 0; fi
rm -rf -- /tmp/colony-tests/spore-nginx; mkdir -p /tmp/colony-tests/spore-nginx; export COLONY_HOME=/tmp/colony-tests/spore-nginx; unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 34000 + $$ % 3000 * 4 )); SP=$("$(dirname "$0")/freeport")
trap 'kill $AG 2>/dev/null; sleep 0.5; pkill -f "$T/run/" 2>/dev/null; for v in $(pgrep -f "/tmp/colony-tests/spore-nginx/"); do kill $v 2>/dev/null; done; sleep 0.5; rm -rf -- /tmp/colony-tests/spore-nginx' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
printf '{"name":"ngx","runtime":"spore","kernel":"%s","initrd":"%s","mem":"256M","replicas":2,"net":"host","expose":%s,"guest_port":80,"probe_every_ms":500,"ready":["sh","-c","curl -sf -m 2 http://127.0.0.1:$PORT/healthz"],"cmd":["/usr/sbin/nginx","-c","/etc/nginx.conf","-g","daemon off;"]}' $K $I $SP > $T/n.json
$C apply -f $T/n.json >/dev/null || ko "apply"
$C agent --interval 200 2>$T/agent.err & AG=$!
i=0; until [ "$($C get | grep -o '"ready":true' | wc -l)" -eq 2 ] || [ $i -gt 120 ]; do sleep 0.2; i=$((i+1)); done
[ "$($C get | grep -o '"ready":true' | wc -l)" -eq 2 ] && ok "2 nginx VMs ready (${i}x200ms)" || ko "ready: $($C get)"
n=0; for k in 1 2 3 4 5 6 7 8; do curl -sf -m 3 http://127.0.0.1:$SP/ | grep -q "nginx in a spore VM" && n=$((n+1)); done
[ $n -eq 8 ] && ok "8/8 requests through the service port" || ko "only $n/8 requests answered"
curl -sf -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:$SP/missing | grep -q 404; [ $? = 0 ] || curl -s -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:$SP/missing | grep -q 404 && ok "404 from nginx itself" || ko "404"
$C delete ngx >/dev/null
i=0; until [ "$(pgrep -f "$T/run/ngx" | wc -l)" -eq 0 ] || [ $i -gt 40 ]; do sleep 0.2; i=$((i+1)); done
[ "$(pgrep -f "$T/run/ngx" | wc -l)" -eq 0 ] && ! pgrep -f "[v]mrelay" >/dev/null && ok "delete stops the VMs and their relays" || ko "leftover: $(pgrep -fa "$T/run/ngx" | cut -c1-80)"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; cat $T/agent.err | tail -3; tail -5 $T/logs/ngx-0.log; exit 1; }
