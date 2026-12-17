#!/bin/bash
# veth.sh in NIPA's vmksft setup (vmksft-net.sh): the series, then the
# series with the base veth.c as a negative control. Run it inside an arm64
# Linux VM with virtme-ng, in a kernel tree that only this script builds:
#   vmksft.sh <tree with the series applied on b7b7a42a794c> <outdir>
set -eo pipefail
S=$(cd "$(dirname "$0")" && pwd)/vmksft-net.sh
W=$1
O=$(mkdir -p "$2" && cd "$2" && pwd)
BASE=b7b7a42a794c

cd "$W"
git diff --quiet HEAD
echo "== patched $(git rev-parse --short HEAD) tree $(git rev-parse --short HEAD^{tree})"
$S build "$W"
$S run "$W" "$O/patched" veth.sh

git checkout $BASE -- drivers/net/veth.c
echo "== stock veth.c $(git rev-parse --short $BASE:drivers/net/veth.c)"
$S build "$W"
$S run "$W" "$O/stock" veth.sh
git checkout HEAD -- drivers/net/veth.c
git diff --quiet HEAD
echo "== done"
