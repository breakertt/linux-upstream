#!/bin/bash
# Does an encapsulated GSO skb that goes through the GRO of a veth keep its
# outer transport header when a bridge forwards it?
#
#   ns ea: vxlan0 10.8.0.1 over a0 10.7.0.1 --- a1 \
#                                                 brx (host, plus vxh: a vxlan
#   ns eb: vxlan0 10.8.0.2 over b0 10.7.0.2 --- b1 /  socket for tunnel GRO)
#
# The probe on veth_xmit(b1) records transport_header - network_header of
# each skb the bridge forwards: 20 is the outer UDP header, 70 the inner one.
#
# usage: [A0_OFF=<feature>] encap-gro.sh <stock|patched> <tcp|udp> [novxh]
set -u
MOD=$1 PROTO=$2 VXH=${3:-vxh}
cd /root
SELF=/usr/src/linux-headers-7.4.0-rc6-netnext-veth/tools/testing/selftests/net

cleanup() {
	ip netns del ea 2>/dev/null; ip netns del eb 2>/dev/null
	ip link del brx 2>/dev/null; ip link del vxh 2>/dev/null
}
cleanup
rmmod veth 2>/dev/null; insmod /root/veth-$MOD.ko || exit 1
echo "module $MOD srcversion `cat /sys/module/veth/srcversion`"

ip netns add ea; ip netns add eb
ip link add brx type bridge; ip link set brx up
for s in a b; do
	ip link add ${s}0 netns e$s type veth peer name ${s}1
	ip link set ${s}1 master brx up
done
ip -n ea addr add 10.7.0.1/24 dev a0; ip -n eb addr add 10.7.0.2/24 dev b0
ip -n ea link set a0 up; ip -n eb link set b0 up
ip -n ea link add vxlan0 type vxlan id 42 dstport 4789 local 10.7.0.1 remote 10.7.0.2 dev a0
ip -n eb link add vxlan0 type vxlan id 42 dstport 4789 local 10.7.0.2 remote 10.7.0.1 dev b0
ip -n ea addr add 10.8.0.1/24 dev vxlan0; ip -n eb addr add 10.8.0.2/24 dev vxlan0
ip -n ea link set vxlan0 up; ip -n eb link set vxlan0 up
[ "$VXH" = vxh ] && ip link add vxh type vxlan id 99 dstport 4789 nolearning && ip link set vxh up

ethtool -K a1 gro on >/dev/null
[ -n "${A0_OFF:-}" ] && ip netns exec ea ethtool -K a0 $A0_OFF off >/dev/null
[ "$PROTO" = udp ] && ethtool -K a1 rx-udp-gro-forwarding on >/dev/null
ip netns exec ea ping -qc 2 10.8.0.2 >/dev/null || { echo "no connectivity"; cleanup; exit 1; }

bpftrace -q -e '
kprobe:veth_xmit /((struct net_device *)arg1)->name == "b1"/ {
	$skb = (struct sk_buff *)arg0;
	$sh = (struct skb_shared_info *)($skb->head + $skb->end);
	@[$skb->transport_header - $skb->network_header, $skb->encapsulation,
	  $sh->gso_type, $sh->gso_size > 0] = count();
}
interval:s:6 { exit(); }' > /tmp/encap-gro.bt &
BT=$!
sleep 2
if [ "$PROTO" = tcp ]; then
	ip netns exec eb iperf3 -s -1 -D
	sleep 0.5
	ip netns exec ea iperf3 -c 10.8.0.2 -t 2 | grep -E 'sender|receiver'
else
	ip netns exec eb $SELF/udpgso_bench_rx -4 &
	sleep 0.5
	ip netns exec ea $SELF/udpgso_bench_tx -4 -S 1400 -s 8400 -M 2000 -D 10.8.0.2 >/dev/null
	kill %?udpgso_bench_rx 2>/dev/null
fi
wait $BT
echo "@[transport - network, encapsulation, gso_type, gso]: skbs"
grep '^@' /tmp/encap-gro.bt
echo "a1 napi skbs: `ethtool -S a1 | awk '/rx_queue_[0-9]+_xdp_packets:/ {s += $2} END {print s + 0}'`"
cleanup
