#!/bin/sh
# Startup probes: liveness and readiness wait until the startup probe passes
# once; an instance whose startup probe never passes within
# startup_timeout_ms is restarted. convert maps startupProbe.
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
REAP=$(cd "$(dirname "$0")" && pwd)/reap
AG=""; trap 'kill $AG 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
st() { $C get | grep -o "\"name\":\"$1\"[^}]*" ; }
waitfor() { i=0; while [ $i -lt 75 ]; do eval "$1" && return 0; sleep 0.2; i=$((i+1)); done; return 1; }
# slow: liveness always fails, but only counts once the startup probe passed
printf '{"name":"slow","cmd":["sleep","60"],"startup":["test","-f","%s/up"],"probe":["false"],"probe_every_ms":100,"probe_fails":1,"startup_timeout_ms":20000}' $T > $T/a.json
printf '{"name":"never","cmd":["sleep","60"],"startup":["false"],"probe_every_ms":100,"startup_timeout_ms":800}' > $T/b.json
$C apply -f $T/a.json >/dev/null && $C apply -f $T/b.json >/dev/null || ko "apply"
$C agent --interval 50 2>/dev/null & AG=$!
waitfor 'st slow-0 | grep -q "\"state\":\"Running\""'; sleep 1.5
st slow-0 | grep -q '"restarts":0' && st slow-0 | grep -q '"ready":false' && ok "before startup passes: no liveness restart, not ready" || ko "gated: $(st slow-0)"
touch $T/up
waitfor 'st slow-0 | grep -q "\"restarts\":[1-9]"' && ok "after startup passes, the failing liveness probe restarts it" || ko "liveness after startup: $(st slow-0)"
waitfor 'st never-0 | grep -q "\"restarts\":[1-9]"' && ok "a startup probe that never passes restarts the instance after startup_timeout_ms" || ko "timeout: $(st never-0)"
kill $AG; AG=""
# ready after startup when there is no readiness probe
$C delete slow >/dev/null 2>&1; $C delete never >/dev/null 2>&1
printf '{"name":"r","cmd":["sleep","60"],"startup":["test","-f","%s/up2"],"probe_every_ms":100}' $T > $T/c.json; $C apply -f $T/c.json >/dev/null
$C agent --interval 50 2>/dev/null & AG=$!
waitfor 'st r-0 | grep -q "\"state\":\"Running\""'; sleep 0.5
st r-0 | grep -q '"ready":false' || ko "ready too early: $(st r-0)"
touch $T/up2
waitfor 'st r-0 | grep -q "\"ready\":true"' && ok "ready once the startup probe passes (no readiness probe)" || ko "ready: $(st r-0)"
printf '{"name":"x","cmd":["sleep","1"],"startup_timeout_ms":5}' > $T/d.json
$C apply -f $T/d.json >/dev/null 2>&1; [ $? = 85 ] && ok "startup_timeout_ms without a startup probe refused" || ko "refusal"
cat > $T/k.yaml <<'Y'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  template:
    spec:
      containers:
      - name: web
        image: x
        command: ["srv"]
        resources: {limits: {cpu: 250m}, requests: {cpu: "100m"}}
        startupProbe:
          exec: {command: ["check"]}
          periodSeconds: 5
          failureThreshold: 4
Y
o=$($C convert -f $T/k.yaml 2>&1); echo "$o" | grep -q '"startup":\["check"\]' && echo "$o" | grep -q '"startup_timeout_ms":20000' && echo "$o" | grep -q '"cpu":"250m"' && ok "convert maps startupProbe (5 s x 4 = 20000 ms) and the cpu limit" || ko "convert: $o"
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
