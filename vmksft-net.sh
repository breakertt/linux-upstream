#!/bin/bash
# Build and run selftests/net programs the way NIPA's vmksft-net executor does
# (nipa contest/remote/vmksft-p.py, lib/vm.py): mrproper, vng build with the
# net, net/af_unix and net/openvswitch configs, make headers, build the net
# selftests, then a vng VM (virtme-ng-init, no systemd) per program.
# Differences from NIPA: arm64 instead of x86_64, TCG (--disable-kvm), and
# DEBUG_INFO_REDUCED=n: vng's arm64 defaults set it, which hides
# DEBUG_INFO_BTF, while NIPA's x86 config has BTF.
#
# Usage, inside an arm64 Linux VM with virtme-ng, on a tree only this script
# builds in:
#   vmksft-net.sh build <tree>
#   vmksft-net.sh run <tree> <outdir> <prog>...
# run writes <outdir>/<prog>.runner.log (run_tests, as NIPA runs it),
# <prog>.log (the program run directly, one line per case; run_tests to a
# file keeps only its summary) and <prog>.dmesg.log.
set -eo pipefail
step=$1 tree=$2
shift 2
# run: make <outdir> absolute before the cd, because the guest cds again
[[ $step == run ]] && out=$(mkdir -p "$1" && cd "$1" && pwd)
cd "$tree"
case $step in
build)
	make mrproper
	vng -v -b -f tools/testing/selftests/net/config \
		-f tools/testing/selftests/net/af_unix/config \
		-f tools/testing/selftests/net/openvswitch/config \
		--configitem DEBUG_INFO_REDUCED=n
	make headers
	make -C tools/testing/selftests TARGETS=net
	;;
run)
	shift
	for prog in "$@"; do
		mkdir -p "$out/$(dirname "$prog")"
		# --force-9p: with virtiofsd installed, vng uses virtiofs, and
		# under TCG the guest's first programs then segfault
		vng -v -r arch/arm64/boot/Image --user root --cpus 4 --disable-kvm \
			--force-9p --rwdir "$out" -e "
			make -C tools/testing/selftests TARGETS=net TEST_PROGS=$prog \
				TEST_GEN_PROGS= run_tests > $out/$prog.runner.log 2>&1
			cd tools/testing/selftests/net && ./$prog > $out/$prog.log 2>&1
			dmesg > $out/$prog.dmesg.log"
		grep -h -E '^(not )?ok |Totals' "$out/$prog.runner.log" "$out/$prog.log"
	done
	;;
esac
