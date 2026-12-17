#!/bin/bash
# Every test of the series, in this order: the two cases of the cover letter (fan-out, tc
# decapsulation), the cost of patch 1 on one veth pair, veth.sh, and the tunnel GRO check.
# Run as root on the node after prep.sh: run-all.sh <dir>
set -u
cd $(dirname $0)
T=$1
mkdir -p $T
./fanout.sh sysconf apply
./fanout.sh all $T/fanout
./decap.sh all $T/decap
./pair.sh all $T/pair
./vethsh.sh > $T/vethsh.log 2>&1
for a in "stock tcp" "patched tcp" "patched tcp novxh" "stock udp" "stock udp novxh"; do
	echo "### encap-gro.sh $a"; timeout 90 ./encap-gro.sh $a; echo
done > $T/encap-gro.log 2>&1
{ echo "### A0_OFF=tso encap-gro.sh stock tcp"; A0_OFF=tso timeout 90 ./encap-gro.sh stock tcp; } >> $T/encap-gro.log 2>&1
echo DONE > $T/ALLDONE
