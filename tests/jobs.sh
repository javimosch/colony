#!/bin/sh
# M7: jobs run to completion, retry up to backoff_limit, repeat with every_s, rerun on spec change.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
printf '{"name":"ok","kind":"job","cmd":["sh","-c","echo done"],"replicas":2}' > $T/a.json
printf '{"name":"bad","kind":"job","cmd":["sh","-c","exit 3"],"backoff_limit":2}' > $T/b.json
printf '{"name":"tick","kind":"job","cmd":["sh","-c","date +%%s%%N"],"every_s":1}' > $T/c.json
for f in a b c; do $C apply -f $T/$f.json >/dev/null; done
$C agent --interval 50 2>/dev/null & AG=$!
sleep 2.5
st ok-0 | grep -q '"state":"Succeeded"' && st ok-1 | grep -q '"state":"Succeeded"' && ok "job succeeds, both completions" || ko "job success: $(st ok-0)"
st ok-0 | grep -q '"runs":1' && ok "a succeeded job is not rerun" || ko "rerun: $(st ok-0)"
st bad-0 | grep -q '"state":"Failed"' && st bad-0 | grep -q '"exit_code":3' && st bad-0 | grep -q '"runs":3' && ok "failing job: 1 + 2 retries, then Failed with exit_code 3" || ko "failed job: $(st bad-0)"
n=$(grep -c . $T/logs/tick-0.log); [ "$n" -ge 2 ] && ok "every_s repeats a job ($n runs)" || ko "every_s ($n)"
printf '{"name":"ok","kind":"job","cmd":["sh","-c","echo v2"],"replicas":2}' > $T/a.json; $C apply -f $T/a.json >/dev/null
i=0; while [ $i -lt 40 ] && ! grep -q v2 $T/logs/ok-0.log 2>/dev/null; do sleep 0.2; i=$((i+1)); done
grep -q v2 $T/logs/ok-0.log && ok "spec change reruns a finished job" || ko "rerun on change"
printf '{"name":"x","kind":"job","cmd":["x"],"expose":80,"net":"host"}' > $T/x.json; $C apply -f $T/x.json >/dev/null 2>&1; [ $? = 85 ] && ok "job with expose refused" || ko "job expose"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
