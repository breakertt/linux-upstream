#!/bin/bash
# A host decapsulates a tunnel in tc and redirects the inner TCP to a veth pair with GRO on
# veth1. The client in netns snd (CPU 4) sends one TCP flow over FOU (IPv4 in UDP to port
# 5555) with TSO off on a0, so the tunnel packets are MTU-sized. No FOU socket exists in netns
# fwd, so a1 gets plain UDP. decap.bpf.c on a1's tc ingress removes the outer IPv4 and UDP
# headers, sets b1's MAC and redirects the inner packet to b0. The server in netns rcv runs on
# CPU 8. The ACKs go back without the tunnel, routed by fwd.
#
#   snd: tun0 (FOU) over a0 --- a1 [tc decap, redirect] b0 --- b1 :rcv
#
#   decap.sh run <napi>/<variant> <dir>
#   decap.sh all <dir>             every setting, $ROUNDS rounds, interleaved
#
# <napi>: how b1's NAPI runs (the other NAPIs are never threaded)
#   threaded  in its thread, pinned to CPU 8
#   softirq   not threaded: in softirq on the CPU that scheduled it
# <variant>:
#   tso-on    stock veth, TSO on b0 (the default): the inner segments go to the backlog
#   tso-off   stock veth, TSO off on b0: the inner segments go through b1's NAPI
#   patched   patched veth, TSO on b0: the inner segments go through b1's NAPI
set -u
SND_CPU=4 RCV_CPU=8 ROUNDS=${ROUNDS:-5} DUR=${DUR:-20} OMIT=${OMIT:-3} WIN=${WIN:-12}
HDR=/usr/src/linux-headers-7.4.0-rc6-netnext-veth/usr/include
cd $(dirname $0)

cleanup() {
	pkill -x iperf3; pkill -x bpftrace
	for n in snd fwd rcv; do ip netns del $n 2>/dev/null; done
	sleep 1
}

load() {
	rmmod veth 2>/dev/null
	insmod /root/veth-$1.ko || exit 1
	[ "$(cat /sys/module/veth/srcversion)" = "$(modinfo -F srcversion /root/veth-$1.ko)" ] || { echo "srcversion mismatch"; exit 1; }
}

tx_b0() { ip -n fwd -s link show b0 | awk '/TX:/ {getline; print $2}'; }

run() {
	local v=$1 out=$2 bpf n mac t0 t1
	mkdir -p $out
	case $v in */patched) load patched ;; *) load stock ;; esac
	cleanup
	modprobe fou
	for n in snd fwd rcv; do ip netns add $n; ip -n $n link set lo up; done
	ip link add a0 netns snd type veth peer name a1 netns fwd
	ip link add b0 netns fwd type veth peer name b1 netns rcv
	ip -n snd addr add 10.9.1.1/24 dev a0; ip -n fwd addr add 10.9.1.2/24 dev a1
	ip -n fwd addr add 10.9.2.1/24 dev b0; ip -n rcv addr add 10.9.2.2/24 dev b1
	for n in "snd a0" "fwd a1" "fwd b0" "rcv b1"; do ip -n ${n% *} link set ${n#* } up; done
	ip -n snd link add tun0 type ipip local 10.9.1.1 remote 10.9.1.2 \
		encap fou encap-sport auto encap-dport 5555
	ip -n snd link set tun0 mtu 1472 up
	ip -n snd addr add 10.9.3.1/32 dev tun0
	ip -n snd route add 10.9.2.0/24 dev tun0 src 10.9.3.1
	ip netns exec snd sysctl -qw net.ipv4.conf.all.rp_filter=0 net.ipv4.conf.a0.rp_filter=0
	ip -n fwd route add 10.9.3.0/24 via 10.9.1.1
	ip -n rcv route add default via 10.9.2.1
	ip netns exec fwd sysctl -qw net.ipv4.ip_forward=1
	ip netns exec snd ethtool -K a0 tso off tx-udp_tnl-segmentation off tx-udp_tnl-csum-segmentation off
	ip netns exec rcv ethtool -K b1 gro on
	[ ${v#*/} = tso-off ] && ip netns exec fwd ethtool -K b0 tso off
	mac=$(ip netns exec rcv cat /sys/class/net/b1/address | sed 's/^/0x/; s/:/,0x/g')
	clang -O2 -g -target bpf -I$HDR -DPORT=5555 -DB1_MAC="$mac" \
		-DB0_IFINDEX=$(ip netns exec fwd cat /sys/class/net/b0/ifindex) \
		-c decap.bpf.c -o /tmp/decap.bpf.o || exit 1
	ip netns exec fwd tc qdisc add dev a1 clsact
	ip netns exec fwd tc filter add dev a1 ingress bpf direct-action obj /tmp/decap.bpf.o sec tc || exit 1
	if [ ${v%/*} = threaded ]; then
		ip netns exec rcv sh -c "echo 1 > /sys/class/net/b1/threaded"
		taskset -pc $RCV_CPU $(pgrep -x "napi/b1-[0-9]+") >/dev/null
	fi
	taskset -c $RCV_CPU ip netns exec rcv iperf3 -s -1 >/dev/null 2>&1 &
	# skbs that enter b1's receive path, after GRO; b0_tx counts the skbs sent into b1 over the same time
	bpftrace -q -e 'tracepoint:net:netif_receive_skb /str(args.name) == "b1"/ { @ = count(); }' \
		> $out/bpf.txt 2>&1 &
	bpf=$!
	sleep 3
	t0=$(tx_b0)
	taskset -c $SND_CPU ip netns exec snd iperf3 -c 10.9.2.2 -t $DUR -O $OMIT -J > $out/iperf.json &
	n=$!
	sleep $((OMIT + 2))
	/root/turbostat --quiet --cpu $SND_CPU,$RCV_CPU --show CPU,Busy% \
		--interval $WIN --num_iterations 1 > $out/turbostat.txt 2>&1
	wait $n
	t1=$(tx_b0)
	kill -INT $bpf; wait $bpf
	echo "$v Gbit/s=$(jq '.end.sum_received.bits_per_second / 1e9' $out/iperf.json | xargs printf %.2f)" \
		"busy:$(awk 'NR > 1 && $1 != "-" {printf " cpu%s=%s", $1, $2}' $out/turbostat.txt)" \
		"b0_tx=$((t1 - t0)) b1_rcv=$(awk '/^@/ {print $2}' $out/bpf.txt)" | tee $out/summary.txt
	cleanup
}

all() {
	local top=$1 r v
	mkdir -p $top
	for r in $(seq 1 $ROUNDS); do
		for v in {threaded,softirq}/{tso-on,tso-off,patched}; do run $v $top/$v/r$r; done
	done | tee -a $top/summary.txt
	echo DONE > $top/DONE
}

"$@"
