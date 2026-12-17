# veth: use the peer's NAPI for TCP and forwarded skbs (v1)

Scripts, raw results and logs for the series in `patches/`.

With TSO on at the sender, `veth_xmit()` puts TCP and forwarded skbs on the backlog of the sending CPU. This
happens even when the peer has a NAPI, threaded or not. Patch 1 sends every skb through the peer's NAPI when the
peer has one. Patch 2 adds a check to `tools/testing/selftests/net/veth.sh`.

## Setup

- One machine: AMD EPYC 7452 (CloudLab d6515), 32 cores in one socket, eight L3 domains of four cores. SMT is off,
  boost is off, and the bench cores have no idle state deeper than C1 (`fanout.sh sysconf apply`).
- One kernel: net-next 8bfefbc8a656, built from the Ubuntu 24.04 config with `VETH=m`, PREEMPT_DYNAMIC and
  `mitigations=off`. The posted v1 is on net-next b7b7a42a794c. `drivers/net/veth.c` and `veth.sh` are the same in
  both trees.
- `prep.sh` builds two `veth.ko` in the same tree: `stock` from the base, and `patched` after `git am` of the
  series. The scripts swap them in the same boot and check the srcversion before each run.
- iperf3 runs for 20 s and omits the first 3 s. turbostat reads Busy% of the bench cores from APERF/MPERF over a
  12 s window inside the run. The kernel has no `CONFIG_IRQ_TIME_ACCOUNTING`, so softirq time is charged to the
  task it interrupts.
- Each test runs 5 rounds. Each round runs every setting once, so slow drifts hit all settings alike.

Each test compares three settings, named the same way in every script:

- `tso-off`: stock veth, TSO off on veth0. veth0 segments the skbs in software, and the segments go through
  veth1's NAPI.
- `tso-on`: stock veth, TSO on (the default). `veth_xmit()` puts the skbs on the backlog of the sending CPU.
- `patched`: patched veth, TSO on. Every skb goes through veth1's NAPI.

The NAPI of veth1 runs either `threaded`, in its own thread, or `softirq`, in softirq on the CPU that schedules it.
That CPU is the sending CPU in every test here.

## Tests

### Fan-out (first case of the cover letter)

`fanout.sh` measures whether the receive path leaves the sending core. One sender netns sends one TCP flow to each
of 1, 2, 4 or 8 receiver netns. Each receiver has its own veth pair, cgroup and core. The iperf3 server and, with
threaded NAPI, the NAPI thread of its veth1 run on that core and in its cgroup. GRO is on at both ends of every pair.

```
                     +-- s1 --veth-- r1 (netns svc1: iperf3 -s, r1 NAPI thread, core 8)
iperf3 -c (netns snd, -- s2 --veth-- r2 (netns svc2: core 12)
core 4)              +-- ...         (svc3 to svc8: cores 16, 20, 24, 28, 2, 10)
```

The sender core and the first seven receiver cores are each in their own L3 domain. Core 10 shares one with core 8.

### tc decapsulation (second case of the cover letter)

`decap.sh` measures whether segments that a tc program redirects into veth0 reach GRO. The client in netns `snd`
sends one TCP flow over FOU, IPv4 in UDP to port 5555. TSO is off on `a0`, so the tunnel packets are MTU-sized.
Netns `fwd` has no FOU socket, so `a1` gets plain UDP that GRO cannot merge. `decap.bpf.c` on the tc ingress of
`a1` removes the outer IPv4 and UDP headers, sets the MAC of `b1` as destination and redirects the packet to `b0`.
GRO is on at `b1`. The ACKs go back without the tunnel, routed by `fwd`.

```
snd: tun0 (FOU) over a0 --- a1 [tc: decapsulate, redirect] b0 --- b1 :rcv
     core 4                                                       iperf3 -s, core 8
```

The setting applies to `b0` and the NAPI of `b1`. `decap.sh` counts the skbs that `b0` sends and the skbs that
enter the receive path of `b1` after GRO. The ratio is the number of segments that GRO merges into one skb.

### One veth pair (below the `---` of patch 1)

`pair.sh` measures what patch 1 costs locally sent TCP when the peer's NAPI is not threaded. One TCP client in
netns `snd` on core 4 sends to a server in netns `svc1` on core 8 over one veth pair, with GRO on at both ends and
TSO on. It runs a TCP stream with iperf3 and a 1-byte TCP_RR with netperf, each with the `stock` and the
`patched` module.

### veth.sh (patch 2)

`vmksft.sh` runs `veth.sh` the way NIPA's vmksft executor does, through `vmksft-net.sh`. It boots virtme-ng on an
arm64 VM under TCG, first with net-next b7b7a42a794c plus the series, then with the base `drivers/net/veth.c` as a
negative control. `vethsh.sh` runs `veth.sh` of the patched tree on the d6515 with the patched module, then with the
stock module.

### Tunnel GRO check (last paragraph of the cover letter)

`encap-gro.sh` checks what veth1's GRO does to an encapsulated GSO skb. A vxlan device in netns `ea` sends over
`a0`--`a1`. A bridge in the host forwards the skbs from `a1` to `b1`, and a vxlan device in netns `eb` receives them.
A vxlan device in the host (`vxh`) gives the GRO of `a1` a UDP tunnel socket. bpftrace on `veth_xmit(b1)` records
`transport_header - network_header` of each skb: 20 is the outer UDP header, 70 the inner one.

## Results

All results come from 2026-12-17. `table.py` makes `results/table.md` from the `summary.txt` file of each test.
Gbit/s is the median of 5 rounds, with the lowest and the highest round in parentheses. Core columns are the median
Busy%. In the fan-out table, the receiver core and the receiver cgroup are averaged over the receivers. The
receiver cgroup is the CPU time charged to the receiver's cgroup, in percent of one core.

### Fan-out

| Receivers | NAPI | Setting | Gbit/s | Sender core | Receiver core | Receiver cgroup |
|---|---|---|---|---|---|---|
| 1 | threaded | TSO off | 10.4 (10.2-10.6) | 100.0% | 97.2% | 97.1% |
| 1 | threaded | TSO on | 21.3 (21.2-21.4) | 100.0% | 69.6% | 61.4% |
| 1 | threaded | TSO on, patched | 22.0 (21.4-23.0) | 100.0% | 86.2% | 82.3% |
| 1 | not threaded | TSO off | 11.0 (10.7-11.0) | 100.0% | 50.1% | 45.2% |
| 1 | not threaded | TSO on | 21.4 (21.0-21.9) | 100.0% | 70.2% | 61.9% |
| 1 | not threaded | TSO on, patched | 20.6 (17.6-21.0) | 100.0% | 68.1% | 60.2% |
| 2 | threaded | TSO off | 10.1 (10.0-10.2) | 100.0% | 48.4% | 45.5% |
| 2 | threaded | TSO on | 21.2 (21.1-21.3) | 100.0% | 35.0% | 30.8% |
| 2 | threaded | TSO on, patched | 23.7 (23.5-23.8) | 100.0% | 45.2% | 41.3% |
| 2 | not threaded | TSO off | 10.9 (10.8-10.9) | 100.0% | 25.3% | 22.6% |
| 2 | not threaded | TSO on | 21.2 (21.1-21.3) | 100.0% | 34.9% | 30.6% |
| 2 | not threaded | TSO on, patched | 20.4 (20.3-20.5) | 100.0% | 34.4% | 30.2% |
| 4 | threaded | TSO off | 9.9 (9.8-9.9) | 100.0% | 24.2% | 23.7% |
| 4 | threaded | TSO on | 20.8 (20.7-20.8) | 100.0% | 17.6% | 15.3% |
| 4 | threaded | TSO on, patched | 25.6 (25.2-25.7) | 100.0% | 23.4% | 21.6% |
| 4 | not threaded | TSO off | 10.7 (10.7-10.7) | 100.0% | 12.9% | 11.5% |
| 4 | not threaded | TSO on | 20.9 (20.4-21.0) | 100.0% | 17.6% | 15.3% |
| 4 | not threaded | TSO on, patched | 19.9 (19.8-20.2) | 100.0% | 17.2% | 15.0% |
| 8 | threaded | TSO off | 9.8 (9.8-9.8) | 100.0% | 12.1% | 12.4% |
| 8 | threaded | TSO on | 20.7 (20.5-20.8) | 100.0% | 8.8% | 7.8% |
| 8 | threaded | TSO on, patched | 29.2 (28.9-29.3) | 100.0% | 11.9% | 11.5% |
| 8 | not threaded | TSO off | 10.7 (10.7-10.7) | 100.0% | 6.5% | 6.2% |
| 8 | not threaded | TSO on | 20.6 (20.5-20.7) | 100.0% | 8.8% | 7.8% |
| 8 | not threaded | TSO on, patched | 19.8 (19.8-19.9) | 100.0% | 8.7% | 7.7% |

- The sender core is 100% busy in every run, so it sets the throughput.
- With threaded NAPI, the patched throughput grows with the number of receivers. With TSO on and the stock veth,
  it stays near 21 Gbit/s, because the sender core also runs every receive path.
- With TSO on and the stock veth, the `napi` counter in `summary.txt` is 0. With the patched veth, every skb that
  veth0 sends goes through veth1's NAPI.
- Without threaded NAPI, the patched veth is 3.7% to 4.8% slower than the stock veth with TSO on.

### tc decapsulation

| NAPI | Setting | Gbit/s | Segments per skb after GRO | Sender core | Receiver core |
|---|---|---|---|---|---|
| threaded | TSO off | 6.6 (6.6-6.7) | 30.1 | 100.0% | 73.3% |
| threaded | TSO on | 4.3 (4.3-4.4) | 1.0 | 100.0% | 57.1% |
| threaded | TSO on, patched | 6.6 (6.6-6.6) | 30.0 | 100.0% | 72.8% |
| not threaded | TSO off | 7.1 (7.1-7.1) | 23.3 | 100.0% | 35.0% |
| not threaded | TSO on | 4.3 (4.3-4.4) | 1.0 | 100.0% | 57.1% |
| not threaded | TSO on, patched | 7.1 (7.1-7.2) | 23.3 | 100.0% | 35.4% |

- With TSO on and the stock veth, every segment enters the receive path of `b1` on its own.
- With the patched veth, GRO on `b1` merges about 23 segments into one skb without threaded NAPI, and the
  throughput rises from 4.3 to 7.1 Gbit/s. Turning TSO off on `b0` gives the same result.
- With threaded NAPI, the NAPI thread and the server share core 8, so the gain is smaller.

### One veth pair

| Module | TCP stream Gbit/s | 1-byte TCP_RR transactions/s | Mean latency us | P99 latency us |
|---|---|---|---|---|
| stock | 21.27 (21.03-21.47) | 54700 (53744-55809) | 18.16 | 22 |
| patched | 20.20 (17.46-20.48) | 50681 (49613-51876) | 19.60 | 23 |

The patched module puts every skb through veth1's NAPI, where GRO cannot merge it. The stream median drops by 5%
and the TCP_RR median by 7%.

### veth.sh

`results/2026-12-17/vmksft/`: with the series, `veth.sh` passes. With the base `veth.c`, only the two new checks
fail, with 0 skbs through NAPI and 110 and 105 on the backlog. dmesg has no warning in either run.

`results/2026-12-17/vethsh.log` comes from the previous revision of patch 2, which slept 0.1 s and then read the
NAPI counter before the TX counter. It gives the same result on the d6515.

### Tunnel GRO check

`results/2026-12-17/encap-gro.log`:

| Traffic | veth | Host vxlan socket | Transport header of the encapsulated GSO skbs |
|---|---|---|---|
| TCP, TSO on | stock | yes | outer (backlog, no GRO) |
| TCP, TSO on | patched | yes | inner |
| TCP, TSO on | patched | no | outer |
| TCP, TSO off on `a0` | stock | yes | inner (GRO merges the segments) |
| UDP GSO, `rx-udp-gro-forwarding` on `a1` | stock | yes | inner |
| UDP GSO, `rx-udp-gro-forwarding` on `a1` | stock | no | outer |

With a UDP tunnel socket on the peer, GRO leaves the transport header on the inner header. The patched veth does
this to locally sent TCP TSO skbs as well. Stock GRO already does it to merged TCP segments and to UDP GSO skbs.

## Run

On the machine, as root, in tmux. The kernel tree must be the installed net-next tree in
`/usr/src/linux-headers-7.4.0-rc6-netnext-veth`, at the measured base.

```
./prep.sh                                    # stock and patched veth.ko, turbostat, selftest programs
./run-all.sh results/<date> 2>&1 | tee results/<date>.log
python3 table.py results/<date> > results/table.md
```

`run-all.sh` applies the bench policy, which lasts until the next reboot, then runs every test in the order above.

## Files

| File | Content |
|---|---|
| `patches/` | the cover letter and the two patches of v1 |
| `prep.sh` | builds both `veth.ko`, turbostat and the selftest programs |
| `run-all.sh` | runs every test |
| `fanout.sh` | the fan-out test, and the bench policy (`sysconf apply`, `sysconf state`) |
| `decap.sh`, `decap.bpf.c` | the tc decapsulation test and its tc program |
| `pair.sh` | the one-pair test |
| `vmksft.sh`, `vmksft-net.sh` | `veth.sh` in NIPA's vmksft setup, with the series and with the base `veth.c` |
| `vethsh.sh` | `veth.sh` with both modules |
| `encap-gro.sh` | the tunnel GRO check |
| `table.py` | the result tables |
| `results/2026-12-17/{fanout,decap,pair}/` | one directory per setting and round: iperf3 JSON or netperf output, turbostat, counters, and `summary.txt` with one line per run |
| `results/2026-12-17/{fanout,pair}/state-*.txt` | kernel, command line, SMT, boost, idle states, irqbalance and TCP sysctls before and after the test |
| `results/2026-12-17/vmksft/{patched,stock}/` | output of `veth.sh`, of its `run_tests` runner and dmesg |
| `results/2026-12-17/vethsh.log`, `encap-gro.log` | logs of `veth.sh` and of the tunnel GRO check |
| `results/2026-12-17/prep.log` | log of `prep.sh` |
| `results/table.md` | output of `table.py` |
