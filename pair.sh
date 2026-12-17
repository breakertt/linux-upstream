#!/bin/bash
# Cost of patch 1 when the peer's NAPI is not threaded.
# One veth pair: TCP client in netns snd on CPU 4, server in netns svc1 on CPU 8.
# GRO on at both ends, TSO on, NAPI not threaded.
#
#   pair.sh run <mod> <test> <dir>   mod: stock | patched, test: stream | rr
#   pair.sh all <dir>                every test and module, interleaved, $ROUNDS rounds
set -u
SND_CPU=4 SVC_CPU=8 ROUNDS=${ROUNDS:-5} DUR=${DUR:-20} OMIT=${OMIT:-3} WIN=${WIN:-12}
TS=/root/turbostat

cleanup() {
	pkill -x iperf3; pkill -x netserver; pkill -x netperf
	for n in snd svc1; do ip netns del $n 2>/dev/null; done
	sleep 1
}

setup() {
	cleanup
	ip netns add snd; ip netns add svc1
	ip -n snd link set lo up; ip -n svc1 link set lo up
	ip link add s1 netns snd type veth peer name r1 netns svc1
	ip -n snd addr add 10.9.1.1/24 dev s1; ip -n svc1 addr add 10.9.1.2/24 dev r1
	ip -n snd link set s1 up; ip -n svc1 link set r1 up
	ip netns exec snd ethtool -K s1 gro on
	ip netns exec svc1 ethtool -K r1 gro on
}

# skbs through r1's NAPI (data), through s1's NAPI (ACKs), packets s1 sent
counters() {
	local ns
	for ns in svc1:r1 snd:s1; do
		printf "napi_%s=%s " ${ns#*:} $(ip netns exec ${ns%:*} ethtool -S ${ns#*:} |
			awk '/rx_queue_[0-9]+_xdp_packets:/ {s += $2} END {print s + 0}')
	done
	ip -n snd -s link show s1 | awk '/TX:/ {getline; printf "tx_s1=%s\n", $2}'
}

load() {
	rmmod veth 2>/dev/null
	insmod /root/veth-$1.ko || exit 1
	[ "$(cat /sys/module/veth/srcversion)" = "$(modinfo -F srcversion /root/veth-$1.ko)" ] || { echo "srcversion mismatch"; exit 1; }
}

run() {
	local mod=$1 test=$2 out=$3 res client
	mkdir -p $out
	load $mod
	setup
	case $test in
	stream)
		taskset -c $SVC_CPU ip netns exec svc1 iperf3 -s -1 >/dev/null 2>&1 &
		sleep 1
		taskset -c $SND_CPU ip netns exec snd iperf3 -c 10.9.1.2 -t $DUR -O $OMIT -J > $out/iperf.json &
		client=$!
		;;
	rr)
		taskset -c $SVC_CPU ip netns exec svc1 netserver -D >/dev/null 2>&1 &
		sleep 1
		taskset -c $SND_CPU ip netns exec snd netperf -H 10.9.1.2 -t TCP_RR -l $DUR -P 0 -- \
			-r 1,1 -o THROUGHPUT,MEAN_LATENCY,P99_LATENCY > $out/netperf.txt &
		client=$!
		;;
	esac
	sleep $((OMIT + 2))
	counters > $out/before.txt
	$TS --quiet --cpu $SND_CPU,$SVC_CPU --show CPU,Busy% --interval $WIN --num_iterations 1 > $out/turbostat.txt 2>&1
	counters > $out/after.txt
	wait $client
	case $test in
	stream) res="Gbit/s=$(jq '.end.sum_received.bits_per_second / 1e9' $out/iperf.json | xargs printf %.2f)" ;;
	rr) res="tps/mean_us/p99_us=$(tr -d ' ' < $out/netperf.txt | paste -sd/)" ;;
	esac
	echo "$mod $test $res busy:$(awk 'NR > 1 && $1 != "-" {printf " cpu%s=%s", $1, $2}' $out/turbostat.txt)" \
		"delta: $(paste -d' ' <(tr ' ' '\n' < $out/before.txt) <(tr ' ' '\n' < $out/after.txt) |
			awk -F'[ =]' 'NF == 4 {printf "%s=%d ", $1, $4 - $2}')" | tee $out/summary.txt
	cleanup
}

all() {
	local top=$1 r t m
	mkdir -p $top
	SVC_CPUS=$SVC_CPU $(dirname $0)/fanout.sh sysconf state > $top/state-before.txt
	for r in $(seq 1 $ROUNDS); do
		for t in stream rr; do
			for m in stock patched; do
				run $m $t $top/$t/$m/r$r
			done
		done
	done | tee -a $top/summary.txt
	SVC_CPUS=$SVC_CPU $(dirname $0)/fanout.sh sysconf state > $top/state-after.txt
	echo DONE > $top/DONE
}

"$@"
