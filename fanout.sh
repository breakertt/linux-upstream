#!/bin/bash
# One sender service sends TCP to N services on one host. Each service has its own netns,
# veth pair, cgroup and core for its server.
#
#   fanout.sh sysconf apply|state     bench policy: SMT off, boost off, only POLL and C1 on bench cores
#   fanout.sh run <napi>/<variant> <N> <dir>   one measurement
#   fanout.sh all <dir>                        every setting, N and round, interleaved
#
# veth GRO is on at both ends in every setting. <napi> is how the veth NAPI runs:
#   threaded   in a NAPI thread; veth1's thread is pinned to the service core and is in its cgroup
#   softirq    not threaded: in softirq on the CPU that wakes it, here the sending CPU
# <variant>:
#   tso-off    stock veth, TSO off on veth0: veth0 segments, every segment goes through veth1's NAPI
#   tso-on     stock veth, TSO on: veth_xmit() puts the skbs on the sending CPU's backlog
#   patched    patched veth, TSO on: every skb goes through veth1's NAPI
set -u
SND_CPU=${SND_CPU:-4}
SVC_CPUS=(${SVC_CPUS:-8 12 16 20 24 28 2 10})
NS=${NS:-"1 2 4 8"} ROUNDS=${ROUNDS:-5}
DUR=${DUR:-20} OMIT=${OMIT:-3} WIN=${WIN:-12}
MOD=${MOD:-/root/veth}	# $MOD-stock.ko, $MOD-patched.ko
CG=/sys/fs/cgroup/fanout
TS=${TS:-/root/turbostat}
c=/sys/devices/system/cpu

cpus() { echo $SND_CPU ${SVC_CPUS[@]}; }

sysconf() {
	case $1 in
	apply)
		modprobe msr
		systemctl stop irqbalance 2>/dev/null
		echo 0 > /proc/sys/kernel/nmi_watchdog
		echo off > $c/smt/control
		if [ -e $c/cpufreq/boost ]; then
			echo 0 > $c/cpufreq/boost
			for g in $c/cpu*/cpufreq/scaling_governor; do echo performance > $g; done
		else
			wrmsr -a 0xc0010015 $(( 0x$(rdmsr 0xc0010015) | 0x2000000 ))	# AMD HWCR.CpbDis
		fi
		# bench cores: every idle state deeper than C1 off
		for i in $(cpus); do
			for s in $c/cpu$i/cpuidle/state*; do
				case $(cat $s/name) in POLL|C1) echo 0 > $s/disable ;; *) echo 1 > $s/disable ;; esac
			done
		done
		# all IRQs off the bench cores
		local rest=$(python3 -c "import sys; b=set(map(int,sys.argv[2:])); print(','.join(str(i) for i in range(int(sys.argv[1])) if i not in b))" \
			$(nproc --all) $(cpus))
		for i in /proc/irq/*/smp_affinity_list; do echo $rest > $i 2>/dev/null; done
		;;
	state)
		uname -a; cat /proc/cmdline
		echo "smt=$(cat $c/smt/control) online=$(cat $c/online) nmi_watchdog=$(cat /proc/sys/kernel/nmi_watchdog)"
		echo "boost=$(cat $c/cpufreq/boost 2>/dev/null) hwcr=$(rdmsr -a 0xc0010015 | sort | uniq -c | tr -s ' \n' ' ')"
		for i in $(cpus); do
			echo "cpu$i L3=$(cat $c/cpu$i/cache/index3/shared_cpu_list)" \
				$(for s in $c/cpu$i/cpuidle/state*; do echo "$(cat $s/name):disable=$(cat $s/disable)"; done)
		done
		systemctl is-active irqbalance
		sysctl net.ipv4.tcp_rmem net.ipv4.tcp_wmem net.core.rmem_max net.core.wmem_max \
			net.ipv4.tcp_congestion_control net.core.default_qdisc
		echo "veth srcversion $(cat /sys/module/veth/srcversion 2>/dev/null)"
		;;
	esac
}

cleanup() {
	local n d
	pkill -x iperf3
	for n in $(ip netns list | awk '/^(snd|svc[0-9]+)/ {print $1}'); do ip netns del $n; done
	sleep 1
	for d in $CG/*/; do [ -d "$d" ] && rmdir "$d"; done
	[ -d $CG ] && rmdir $CG
	return 0
}

# start "$@" in cgroup $1 on CPU $2
in_cg() {
	local cg=$1 cpu=$2; shift 2
	sh -c 'echo $$ > "$0"; exec taskset -c '$cpu' "$@"' $CG/$cg/cgroup.procs "$@"
}

napi_thread() { pgrep -x "napi/$1-[0-9]+"; }

# per veth pair: skbs through veth1's NAPI, skbs veth0 sent (NAPI + backlog)
counters() {
	local i
	for i in $(seq 1 $N); do
		echo "svc$i napi=$(ip netns exec svc$i ethtool -S r$i | awk '/rx_queue_[0-9]+_xdp_packets:/ {s += $2} END {print s + 0}')" \
			"tx=$(ip -n snd -s link show s$i | awk '/TX:/ {getline; print $2}')" \
			"drop=$(ip -n snd -s link show s$i | awk '/TX:/ {getline; print $4}')"
	done
	for i in snd $(seq -f svc%g 1 $N); do echo "cg $i $(awk '/^usage_usec/ {print $2}' $CG/$i/cpu.stat)"; done
}

run() {
	SETTING=$1 N=$2 OUT=$3
	local i cpu
	mkdir -p $OUT
	cleanup
	echo +cpu > /sys/fs/cgroup/cgroup.subtree_control
	mkdir -p $CG; echo +cpu > $CG/cgroup.subtree_control; mkdir $CG/snd
	ip netns add snd
	ip -n snd link set lo up
	for i in $(seq 1 $N); do
		cpu=${SVC_CPUS[$((i - 1))]}
		mkdir $CG/svc$i
		ip netns add svc$i
		ip -n svc$i link set lo up
		ip link add s$i netns snd type veth peer name r$i netns svc$i
		ip -n snd addr add 10.9.$i.1/24 dev s$i
		ip -n svc$i addr add 10.9.$i.2/24 dev r$i
		ip -n snd link set s$i up
		ip -n svc$i link set r$i up
		ip netns exec snd ethtool -K s$i gro on
		ip netns exec svc$i ethtool -K r$i gro on
		[ ${SETTING#*/} = tso-off ] && ip netns exec snd ethtool -K s$i tso off
		if [ ${SETTING%/*} = threaded ]; then
			ip netns exec snd sh -c "echo 1 > /sys/class/net/s$i/threaded"
			ip netns exec svc$i sh -c "echo 1 > /sys/class/net/r$i/threaded"
			local t=$(napi_thread r$i) u=$(napi_thread s$i)
			taskset -pc $cpu $t >/dev/null && echo $t > $CG/svc$i/cgroup.procs
			taskset -pc $SND_CPU $u >/dev/null && echo $u > $CG/snd/cgroup.procs
		fi
		in_cg svc$i $cpu ip netns exec svc$i iperf3 -s -1 -p 5201 >/dev/null 2>&1 &
	done
	sleep 1
	ip netns exec snd ethtool -k s1 | grep -E '^(tcp-segmentation-offload|generic-receive-offload):' > $OUT/s1-features.txt
	for i in $(seq 1 $N); do
		in_cg snd $SND_CPU ip netns exec snd iperf3 -c 10.9.$i.2 -p 5201 -t $DUR -O $OMIT -J > $OUT/iperf-$i.json &
	done
	sleep $((OMIT + 2))
	counters > $OUT/before.txt
	$TS --quiet --cpu $(cpus | tr ' ' ,) --show CPU,Busy%,Bzy_MHz --interval $WIN --num_iterations 1 > $OUT/turbostat.txt 2>&1
	counters > $OUT/after.txt
	wait
	summary
	cleanup
}

summary() {
	local i gbps=0 g
	local line="$SETTING N=$N"
	for i in $(seq 1 $N); do
		g=$(jq '.end.sum_received.bits_per_second / 1e9' $OUT/iperf-$i.json)
		line+=" svc$i=$(printf %.2f $g)"
		gbps=$(echo "$gbps + $g" | bc -l)
	done
	line+=" total=$(printf %.2f $gbps)Gbit/s"
	line+=" busy:$(awk 'NR > 1 && $1 != "-" {printf " cpu%s=%s", $1, $2}' $OUT/turbostat.txt)"
	line+=" cg%:$(join <(awk '$1 == "cg" {print $2, $3}' $OUT/before.txt | sort) <(awk '$1 == "cg" {print $2, $3}' $OUT/after.txt | sort) |
		awk -v w=$WIN '{printf " %s=%.1f", $1, ($3 - $2) / (w * 1e4)}')"
	line+=" napi/tx/drop:$(join <(awk '$1 ~ /^svc/' $OUT/before.txt) <(awk '$1 ~ /^svc/' $OUT/after.txt) |
		awk '{for (i = 2; i <= 7; i++) {split($i, v, "="); x[i] = v[2]}
		      printf " %s=%d/%d/%d", $1, x[5] - x[2], x[6] - x[3], x[7] - x[4]}')"
	echo "$line" | tee $OUT/summary.txt
}

load() {
	rmmod veth 2>/dev/null
	insmod $MOD-$1.ko || exit 1
	[ "$(cat /sys/module/veth/srcversion)" = "$(modinfo -F srcversion $MOD-$1.ko)" ] || { echo "srcversion mismatch"; exit 1; }
}

all() {
	local top=$1 r n s
	mkdir -p $top
	sysconf state > $top/state-before.txt
	for r in $(seq 1 $ROUNDS); do
		for n in $NS; do
			for s in {threaded,softirq}/{tso-off,tso-on,patched}; do
				case $s in */patched) load patched ;; *) load stock ;; esac
				run $s $n $top/$s/n$n/r$r
			done
		done
	done | tee -a $top/summary.txt
	sysconf state > $top/state-after.txt
	echo "DONE" > $top/DONE
}

"$@"
