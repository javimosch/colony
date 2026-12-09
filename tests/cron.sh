#!/bin/sh
# Cron schedules for jobs: no run on apply, runs on schedule, Forbid skips a
# run while one is going, Replace restarts it, validation, `colony cron`,
# convert. COLONY_CRON_TICK_MS=1000 makes a cron minute last one second.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; T=$(mktemp -d /tmp/colony-tests/XXXXXX); export COLONY_HOME=$T; unset COLONY_SERVER
AG=""
cleanup() { for p in tick slow rep later; do $C delete $p >/dev/null 2>&1; done; [ -n "$AG" ] && sleep 0.5; kill $AG 2>/dev/null; $C agent --once >/dev/null 2>&1; }
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'cleanup; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
waitfor() { i=0; while [ $i -lt 60 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
F=1765152000  # 2025-12-08T00:00Z, a Monday
[ "$($C cron '0 3 * * 1-5' --from $F --count 2)" = '{"schedule":"0 3 * * 1-5","tz":"UTC","next":["2025-12-08T03:00","2025-12-09T03:00"]}' ] && ok "cron: weekdays at 03:00" || ko "cron weekdays: $($C cron '0 3 * * 1-5' --from $F --count 2)"
$C cron '0 12 1 * 0' --from $F --count 4 | grep -q '"2025-12-14T12:00","2025-12-21T12:00","2025-12-28T12:00","2026-01-01T12:00"' && ok "cron: day 1 OR Sunday when both are set" || ko "cron or-rule"
$C cron '0 0 29 2 *' --from $F --count 1 | grep -q 2028-02-29 && $C cron '0 0 31 * *' --from $F --count 3 | grep -q '"2025-12-31T00:00","2026-01-31T00:00","2026-03-31T00:00"' && ok "cron: leap day, months without a 31st skipped" || ko "cron calendar"
$C cron '30 8 * * *' --tz Europe/Paris --from $F --count 1 | grep -q '2025-12-08T08:30' && ok "cron: Europe/Paris wall clock" || ko "cron tz"
$C cron '60 * * * *' >/dev/null 2>&1; [ $? = 85 ] && ok "cron: minute 60 refused" || ko "cron bad"
export COLONY_CRON_TICK_MS=1000
printf '{"name":"tick","kind":"job","schedule":"* * * * *","cmd":["sh","-c","date +%%s%%N"]}' > $T/a.json
printf '{"name":"slow","kind":"job","schedule":"* * * * *","cmd":["sh","-c","echo start; sleep 2.5"]}' > $T/b.json
printf '{"name":"rep","kind":"job","schedule":"* * * * *","concurrency":"Replace","cmd":["sh","-c","echo start; exec sleep 100"]}' > $T/c.json
printf '{"name":"later","kind":"job","schedule":"@yearly","cmd":["sh","-c","echo ran"]}' > $T/d.json
for f in a b c d; do $C apply -f $T/$f.json >/dev/null || ko "apply $f"; done
$C agent --interval 50 2>$T/agent.err & AG=$!
sleep 1.5
st later-0 | grep -q '"runs":0' && st later-0 | grep -q 'waiting for schedule @yearly' && [ ! -s $T/logs/later-0.log ] && ok "no run on apply; reason names the schedule" || ko "apply: $(st later-0)"
waitfor '[ "$(cat $T/logs/tick-0.log 2>/dev/null | grep -c .)" -ge 3 ]' && ok "runs on schedule ($(grep -c . $T/logs/tick-0.log) runs)" || ko "schedule: $(st tick-0)"
waitfor 'grep -q "\"cron\":\"skipped\",\"instance\":\"slow-0\"" $T/agent.err' && ok "Forbid: a due run is skipped while the last is going" || ko "forbid"
waitfor '[ "$(cat $T/logs/rep-0.log 2>/dev/null | grep -c start)" -ge 3 ]' && ok "Replace: the running one is stopped and a new run starts" || ko "replace: $(cat $T/logs/rep-0.log)"
for bad in '"kind":"job","schedule":"* * *"' '"schedule":"@daily"' '"kind":"job","schedule":"@daily","every_s":5' '"kind":"job","schedule":"@daily","tz":"Mars/Base"' '"kind":"job","schedule":"@daily","concurrency":"Allow"' '"kind":"job","tz":"UTC"'; do
  printf '{"name":"x","cmd":["x"],%s}' "$bad" > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] || ko "accepted $bad"; done; ok "bad schedule, tz, concurrency, mixes refused"
cat > $T/k.yaml <<'Y'
apiVersion: batch/v1
kind: CronJob
metadata: {name: report}
spec:
  schedule: "0 3 * * 1-5"
  timeZone: Europe/Paris
  concurrencyPolicy: Replace
  jobTemplate:
    spec:
      template:
        spec:
          containers:
          - {name: r, image: x, command: ["report"]}
Y
o=$($C convert -f $T/k.yaml 2>&1)
echo "$o" | grep -q '"schedule":"0 3 \* \* 1-5"' && echo "$o" | grep -q '"tz":"Europe/Paris"' && echo "$o" | grep -q '"concurrency":"Replace"' && ! echo "$o" | grep -q every_s && ok "convert: CronJob keeps schedule, timeZone, concurrencyPolicy" || ko "convert: $o"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
