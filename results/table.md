## Fan-out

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

## tc decapsulation

| NAPI | Setting | Gbit/s | Segments per skb after GRO | Sender core | Receiver core |
|---|---|---|---|---|---|
| threaded | TSO off | 6.6 (6.6-6.7) | 30.1 | 100.0% | 73.3% |
| threaded | TSO on | 4.3 (4.3-4.4) | 1.0 | 100.0% | 57.1% |
| threaded | TSO on, patched | 6.6 (6.6-6.6) | 30.0 | 100.0% | 72.8% |
| not threaded | TSO off | 7.1 (7.1-7.1) | 23.3 | 100.0% | 35.0% |
| not threaded | TSO on | 4.3 (4.3-4.4) | 1.0 | 100.0% | 57.1% |
| not threaded | TSO on, patched | 7.1 (7.1-7.2) | 23.3 | 100.0% | 35.4% |

## One veth pair, NAPI not threaded

| Module | TCP stream Gbit/s | 1-byte TCP_RR transactions/s | Mean latency us | P99 latency us |
|---|---|---|---|---|
| stock | 21.27 (21.03-21.47) | 54700 (53744-55809) | 18.16 | 22 |
| patched | 20.20 (17.46-20.48) | 50681 (49613-51876) | 19.60 | 23 |
