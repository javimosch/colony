#!/bin/sh
# machin-esetres (S3-like object store) as a colony service: host binary bound
# read-only, data in the volume s3data, readiness on /healthz, a bucket round trip
# through the service port, data kept across an instance restart, and an
# aws-cli SigV4 round trip when aws is installed. Skips (PASS) without the
# binary (ESETRES_BIN, default ~/ai/machin-esetres/machin-esetres).
set -u
C=$(cd "$(dirname "$0")/.." && pwd)/build/colony
E=${ESETRES_BIN:-$HOME/ai/machin-esetres/machin-esetres}
[ -x "$E" ] || { echo "skipped: no esetres binary"; echo PASS; exit 0; }
mkdir -p /tmp/colony-tests; export COLONY_HOME=$(mktemp -d /tmp/colony-tests/XXXXXX); unset COLONY_SERVER; T=$COLONY_HOME
export COLONY_PORT_BASE=$(( 30000 + $$ % 3000 * 4 )); SP=$("$(dirname "$0")/freeport")
REAP=$(cd "$(dirname "$0")" && pwd)/reap
trap 'kill $AG 2>/dev/null; sleep 0.3; pkill -f "$T/" 2>/dev/null; "$REAP" "$T"' EXIT
fails=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fails=$((fails+1)); }
mkdir -p $T/bin $T/volumes/s3data && cp "$E" $T/bin/esetres
TOK=$($T/bin/esetres -d $T/volumes/s3data bucket create media | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
[ -n "$TOK" ] && ok "bucket created on the host" || ko "bucket create"
printf '{"name":"s3","cmd":["sh","-c","exec /esetres/esetres -d /data serve --port $PORT"],"binds":["%s/bin:/esetres:ro"],"volumes":["s3data:/data"],"net":"host","expose":%s,"replicas":1,"probe_every_ms":300,"ready":["sh","-c","curl -sf -m 1 http://127.0.0.1:$PORT/healthz"]}' $T $SP > $T/s3.json
$C apply -f $T/s3.json >/dev/null || ko "apply"
$C agent --interval 200 2>$T/agent.err & AG=$!
i=0; until $C get | grep -q '"ready":true' || [ $i -gt 50 ]; do sleep 0.2; i=$((i+1)); done
$C get | grep -q '"ready":true' && ok "ready (${i}x200ms)" || ko "ready: $($C get)"
U=http://127.0.0.1:$SP/b/media/o/hello.txt; A="Authorization: Bearer $TOK"
echo "hello from colony" > $T/in.txt
curl -sf -m 3 -X PUT -H "$A" --data-binary @$T/in.txt $U >/dev/null && ok "PUT through the service port" || ko "PUT"
[ "$(curl -sf -m 3 -H "$A" $U)" = "hello from colony" ] && ok "GET returns the bytes" || ko "GET"
[ "$(curl -s -m 3 -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer wrong' $U)" = 401 ] && ok "wrong token is 401" || ko "auth"
pid=$($C get | sed -n 's/.*"pid":\([0-9]*\).*/\1/p'); kill $pid
i=0; until [ "$($C get | sed -n 's/.*"pid":\([0-9]*\).*/\1/p')" != "$pid" ] && $C get | grep -q '"ready":true' || [ $i -gt 50 ]; do sleep 0.2; i=$((i+1)); done
[ "$(curl -sf -m 3 -H "$A" $U)" = "hello from colony" ] && ok "object survives an instance restart" || ko "after restart: $($C get)"
if command -v aws >/dev/null; then
  # SigV4 through colony's proxy: access key = bucket, secret = bucket token
  export AWS_ACCESS_KEY_ID=media AWS_SECRET_ACCESS_KEY=$TOK AWS_DEFAULT_REGION=us-east-1 AWS_EC2_METADATA_DISABLED=true
  echo "via aws-cli" > $T/a.txt
  aws --endpoint-url http://127.0.0.1:$SP s3 cp $T/a.txt s3://media/aws/a.txt >/dev/null 2>$T/aws.err &&
  aws --endpoint-url http://127.0.0.1:$SP s3 cp s3://media/aws/a.txt $T/b.txt >/dev/null 2>>$T/aws.err &&
  cmp -s $T/a.txt $T/b.txt && aws --endpoint-url http://127.0.0.1:$SP s3 ls s3://media/ --recursive 2>>$T/aws.err | grep -q hello.txt \
    && ok "aws-cli SigV4 cp up/down + ls through the service port" || ko "aws-cli: $(tail -2 $T/aws.err)"
else echo "skipped aws-cli check: aws not installed"; fi
[ $fails -eq 0 ] && echo PASS || { echo "$fails failed"; tail -3 $T/agent.err; tail -5 $T/logs/s3-0.log; exit 1; }
