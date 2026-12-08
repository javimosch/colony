#!/bin/sh
# Every suite, 4 at a time; each has its own ports, scratch dir and a 30 s cap.
cd "$(dirname "$0")" && f=0
mkdir -p /tmp/colony-tests/out
S="local lifecycle cluster services images config jobs resources placement maint ready discovery events rlogs metrics security restore selfops spore spore-nginx ex-esetres volumes ex-bkn ex-grange conformance"
echo $S | tr ' ' '\n' | xargs -P 4 -I{} sh -c 'timeout 30 ./{}.sh > /tmp/colony-tests/out/{}.log 2>&1'
for t in $S; do
  r=$(tail -1 /tmp/colony-tests/out/$t.log); echo "$t: $r"
  [ "$r" = PASS ] || { f=1; grep -A3 FAIL /tmp/colony-tests/out/$t.log; }
done
# scratch dirs live under one literal path
rm -rf /tmp/colony-tests
exit $f
