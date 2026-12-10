#!/bin/sh
# Light suites 4 at a time, then the heavy ones (VMs, real apps under load) one
# by one so they do not starve the timing-sensitive suites. Each suite has its
# own ports, scratch dir and a 30 s cap.
cd "$(dirname "$0")" && f=0
mkdir -p /tmp/colony-tests/out
L="convert convert-vm kuberbac spread quorum synclog synclog-chaos synclog-seed synclog-install join volops namespaces rbac ha kapply kubeapi kubewrite kubelogs kubeexec kubepf helm kubectl limits volsize snapshots snapcopy startup stateful daemon clusterip ingress ingress-tls cron scheduling net files local lifecycle cluster services images config jobs resources placement maint ready discovery events rlogs metrics security restore selfops volumes conformance"
H="spore spore-nginx oci oci-storage oci-private ex-esetres ex-bkn ex-grange ex-vigie ex-poche ex-sso ex-vault"
S="$L $H"
echo $L | tr ' ' '\n' | xargs -P 4 -I{} sh -c 'timeout 30 ./{}.sh > /tmp/colony-tests/out/{}.log 2>&1'
for t in $H; do timeout 30 ./$t.sh > /tmp/colony-tests/out/$t.log 2>&1; done
for t in $S; do
  r=$(tail -1 /tmp/colony-tests/out/$t.log); echo "$t: $r"
  [ "$r" = PASS ] || { f=1; grep -A3 FAIL /tmp/colony-tests/out/$t.log; }
done
# scratch dirs live under one literal path
rm -rf /tmp/colony-tests
exit $f
