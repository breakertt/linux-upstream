#!/bin/bash
# Build stock and patched veth.ko, the veth.sh selftest programs and turbostat from the installed
# net-next tree, with the patches of the series in patches/ next to this script. Run as root on
# the node, with the tree at the measured base; log next to this script.
set -ex
T=/usr/src/linux-headers-7.4.0-rc6-netnext-veth
P=$(cd $(dirname $0) && pwd)/patches
apt-get install -y -q iperf3 jq bc clang llvm libelf-dev libcap-dev ethtool >/dev/null
cd $T
git config user.name "Tianyi Gao"; git config user.email tianyi@cloudflare.com
# MODULE_SIG_FORCE is off and certs/ has no signing_key.x509 after make clean: both modules stay unsigned
mod() {
	make -s -j$(nproc) M=drivers/net >/dev/null
	cp drivers/net/veth.ko /root/veth-$1.ko
	modinfo -F srcversion /root/veth-$1.ko
}
git log --oneline -1
mod stock
git am $P/0001-*.patch $P/0002-*.patch
git log --oneline -3
mod patched
make -s -C tools/power/x86/turbostat >/dev/null && cp tools/power/x86/turbostat/turbostat /root/turbostat
make -s headers >/dev/null
make -s -C tools/testing/selftests/net udpgso_bench_tx udpgso_bench_rx >/dev/null
make -s -C tools/testing/selftests/net/lib >/dev/null
ls -l tools/testing/selftests/net/udpgso_bench_tx tools/testing/selftests/net/udpgso_bench_rx tools/testing/selftests/net/lib/xdp_dummy.bpf.o /root/veth-*.ko /root/turbostat
echo PREP-OK
