#!/bin/sh
# Every suite; each is under ~10 s.
cd "$(dirname "$0")" && f=0
for t in local lifecycle cluster services images config jobs resources placement maint ready discovery events rlogs metrics security restore conformance; do
  r=$(timeout 30 ./$t.sh 2>&1 | tail -1); echo "$t: $r"; [ "$r" = PASS ] || f=1
done
# scratch dirs live under one literal path
rm -rf /tmp/colony-tests
exit $f
