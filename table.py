#!/usr/bin/env python3
"""Print the result tables from the summary lines of a run.

usage: table.py results/<date> > results/table.md

Each value is the median of the rounds. Gbit/s also gives the lowest and
the highest round. Core values are turbostat Busy%. In the fan-out table
the sender core is $SND_CPU and the receiver cores are the first N of
$SVC_CPUS, with the defaults of fanout.sh. "Receiver cgroup" is the CPU
time charged to each receiver's cgroup in percent of one core. Receiver
values are averaged over the receivers.
"""
import os
import re
import sys
from collections import defaultdict
from statistics import mean, median

top = sys.argv[1]
NAPI = {"threaded": "threaded", "softirq": "not threaded"}
VARIANTS = {"tso-off": "TSO off", "tso-on": "TSO on", "patched": "TSO on, patched"}
SND = int(os.environ.get("SND_CPU", 4))
SVC = [int(c) for c in os.environ.get("SVC_CPUS", "8 12 16 20 24 28 2 10").split()]


def num(key, line):
    return float(re.search(rf"{key}=([\d.]+)", line)[1])


def busy(line):
    return {int(c): float(b) for c, b in re.findall(r"cpu(\d+)=([\d.]+)", line)}


def spread(v, fmt=".1f"):
    return f"{median(v):{fmt}} ({min(v):{fmt}}-{max(v):{fmt}})"


def pct(v):
    return f"{median(v):.1f}%"


def setting(s):
    napi, variant = s.split("/")
    return list(NAPI).index(napi), list(VARIANTS).index(variant)


def label(s):
    napi, variant = s.split("/")
    return f"{NAPI[napi]} | {VARIANTS[variant]}"


def runs(name):
    return defaultdict(lambda: defaultdict(list)), open(f"{top}/{name}/summary.txt")


def fanout():
    res, lines = runs("fanout")
    for line in lines:
        s, n, b = line.split()[0], int(num("N", line)), busy(line)
        cg = re.findall(r"svc\d+=([\d.]+)", line.split("cg%:")[1].split("napi/")[0])
        r = res[(n, s)]
        r["gbit"].append(num("total", line))
        r["snd"].append(b[SND])
        r["rcv"].append(mean(b[c] for c in SVC[:n]))
        r["cg"].append(mean(map(float, cg)))
    print("## Fan-out\n")
    print("| Receivers | NAPI | Setting | Gbit/s | Sender core | Receiver core | Receiver cgroup |")
    print("|---|---|---|---|---|---|---|")
    for (n, s), r in sorted(res.items(), key=lambda i: (i[0][0], *setting(i[0][1]))):
        print(f"| {n} | {label(s)} | {spread(r['gbit'])} | {pct(r['snd'])} | {pct(r['rcv'])} | {pct(r['cg'])} |")


def decap():
    res, lines = runs("decap")
    for line in lines:
        b, r = busy(line), res[line.split()[0]]
        r["gbit"].append(num("Gbit/s", line))
        r["seg"].append(num("b0_tx", line) / num("b1_rcv", line))
        r["snd"].append(b.pop(SND))
        r["rcv"].append(b.popitem()[1])
    print("\n## tc decapsulation\n")
    print("| NAPI | Setting | Gbit/s | Segments per skb after GRO | Sender core | Receiver core |")
    print("|---|---|---|---|---|---|")
    for s, r in sorted(res.items(), key=lambda i: setting(i[0])):
        print(f"| {label(s)} | {spread(r['gbit'])} | {median(r['seg']):.1f} | {pct(r['snd'])} | {pct(r['rcv'])} |")


def pair():
    res, lines = runs("pair")
    for line in lines:
        mod, test = line.split()[:2]
        r = res[(test, mod)]
        if test == "stream":
            r["gbit"].append(num("Gbit/s", line))
        else:
            tps, lat, p99 = map(float, re.search(r"p99_us=([\d.]+),([\d.]+),([\d.]+)", line).groups())
            r["tps"].append(tps)
            r["lat"].append(lat)
            r["p99"].append(p99)
    print("\n## One veth pair, NAPI not threaded\n")
    print("| Module | TCP stream Gbit/s | 1-byte TCP_RR transactions/s | Mean latency us | P99 latency us |")
    print("|---|---|---|---|---|")
    for mod in ("stock", "patched"):
        s, rr = res[("stream", mod)], res[("rr", mod)]
        print(f"| {mod} | {spread(s['gbit'], '.2f')} | {spread(rr['tps'], '.0f')} "
              f"| {median(rr['lat']):.2f} | {median(rr['p99']):.0f} |")


fanout()
decap()
pair()
