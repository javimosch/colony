#!/bin/sh
# Limits are enforced, not only scheduled: a busy loop with cpu 200m stays
# near 0.2 of a core (the agent pauses the instance's processes when the
# kernel cap is not available); without cpu it takes a whole core; a pod that
# allocates past its mem is killed and reported (OOMKilled), then restarted.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T/l; unset COLONY_SERVER
AG=""
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap '$C delete spin >/dev/null 2>&1; $C delete free >/dev/null 2>&1; $C delete hog >/dev/null 2>&1; sleep 0.5; kill $AG 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
# CPU ticks (1/100 s) used by a process and all its descendants
ticks() { awk -v root="$1" 'BEGIN{
  while ((("ls /proc") | getline d) > 0) if (d ~ /^[0-9]+$/) { f="/proc/" d "/stat"; if ((getline l < f) > 0) { sub(/^.*\) /,"",l); split(l,a," "); pp[d]=a[2]; t[d]=a[12]+a[13] } close(f) }
  in_[root]=1; ch=1; while (ch) { ch=0; for (p in pp) if (!(p in in_) && (pp[p] in in_)) { in_[p]=1; ch=1 } }
  s=0; for (p in in_) s+=t[p]; print s }'; }
pidof_inst() { $C get | grep -o "\"name\":\"$1\"[^}]*" | grep -o '"pid":[0-9]*' | cut -d: -f2; }
printf '{"name":"spin","cpu":"200m","cmd":["sh","-c","while :; do :; done"]}' > $T/s.json
printf '{"name":"free","cmd":["sh","-c","while :; do :; done"]}' > $T/f.json
$C apply -f $T/s.json >/dev/null; $C apply -f $T/f.json >/dev/null
$C agent --interval 100 2>$T/agent.err & AG=$!
waitfor '[ -n "$(pidof_inst spin-0)" ] && [ -n "$(pidof_inst free-0)" ]' || ko "running"
sleep 1
S=$(pidof_inst spin-0); F=$(pidof_inst free-0)
s0=$(ticks $S); f0=$(ticks $F); sleep 3; s1=$(ticks $S); f1=$(ticks $F)
su=$(( (s1-s0) / 3 )); fu=$(( (f1-f0) / 3 ))   # percent of one core
echo "     spin (200m): ${su}% of a core, free: ${fu}%"
[ $su -le 30 ] && [ $su -ge 8 ] && ok "cpu 200m holds a busy loop near 20% ($su%)" || ko "cpu limit: $su%"
[ $fu -ge 60 ] && ok "no cpu: the loop takes a core ($fu%), so the limit is what holds spin" || ko "free: $fu%"
$C delete spin >/dev/null; $C delete free >/dev/null
waitfor "[ -z \"\$(pidof_inst spin-0)\" ] && ! kill -0 $S 2>/dev/null" && ok "a throttled instance still stops cleanly" || ko "stop: $(ps -o pid,stat -p $S 2>&1 | tail -1)"
printf '{"name":"hog","mem":"32M","cmd":["sh","-c","echo start; x=a; while :; do x=$x$x$x$x; done"]}' > $T/h.json
$C apply -f $T/h.json >/dev/null
waitfor '$C get | grep -q "\"name\":\"hog-0\"[^}]*\"restarts\":[1-9]"' && ok "past its mem the pod is killed and restarted" || ko "mem: $($C get | grep -o '"name":"hog-0"[^}]*')"
waitfor '$C get | grep -q "\"name\":\"hog-0\"[^}]*\"reason\":\"[^\"]*OOMKilled"' && ok "the reason says OOMKilled" || ko "reason: $($C get | grep -o '"name":"hog-0"[^}]*')"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
