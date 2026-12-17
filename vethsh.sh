#!/bin/bash
# veth.sh with the patched module, then with the stock module (negative control)
cd /usr/src/linux-headers-7.4.0-rc6-netnext-veth/tools/testing/selftests/net
for m in patched stock; do
	rmmod veth 2>/dev/null; insmod /root/veth-$m.ko
	echo "=== $m srcversion $(cat /sys/module/veth/srcversion) $(modinfo -F srcversion /root/veth-$m.ko)"
	dmesg -C
	timeout 900 ./veth.sh 2>&1; echo "exit $?"
	dmesg | grep -vE "IPv6|ADDRCONF|entered|left|renamed|taints kernel|module verification" | tail -5
done
