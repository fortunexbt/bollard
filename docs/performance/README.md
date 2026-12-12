# Discovery performance

## 2026-12-13 · Idle footprint with the panel closed

Measured with `scripts/measure-usage.c` over 60 s windows after a 100 s warm-up, release builds, menu bar readouts set to load, memory, CPU and servers, on a Mac under a load average of 4 to 12 from other builds. Two runs each.

| | CPU, one core | Footprint |
|---|---:|---:|
| Before | 1.26 to 1.29% | 37 to 112 MB, swinging every second or two |
| After | 0.43 to 0.56% | 33 to 35 MB, flat |

- The menu bar readouts published the panel's whole sample history every two seconds, so the closed panel redrew and held up to 120 MB of graphics memory. They now read their own latest sample, and the history is published only while the panel is open.
- With the panel closed the readouts change every five seconds, as Activity Monitor does by default. Each change makes AppKit render the status item again for every display.
- Apps' activation policies are asked once per app instance and refreshed every five minutes. Asking was a LaunchServices round trip per app on every scan.
- `launchctl list` runs only when a process launchd started appears. Orphans reparented to launchd keep their original parent's unique ID and can't carry a label.

## 2026-12-12 · 4.0 development measurements

[Release-mode benchmark](scan-2026-12-12.json) on an Apple silicon Mac with 1,553 processes, 143 listeners and 42 workload rows. Over 15 samples, the median scanning-thread CPU cost was **22.25 ms** per warm scan and **18.68 ms** per closed-panel scan. The first scan took 104.77 ms of CPU. The screenshot listing and session lookup are separate measurements. These figures exclude time waiting to run, window rendering and page loads.

Run `swift run -c release BollardBench` to collect a fresh sample. The process mix, inspection permissions and native hardware affect these numbers. Compare like-for-like snapshots using [the coverage check](coverage.md). Earlier versions below used different workloads and discovery rules.

## 2026-11-19 scan cost under load (3.0.1)

`BollardBench` now reports CPU time on the scanning thread, because wall time on a busy Mac measures the other work. 3.0.0 and 3.0.1 were built and run minutes apart on the same Mac while it was saturated (10 cores, load average about 150, 900 to 930 processes, about 76 workloads and 74 sockets). `scan-2026-11-19.json` is the 3.0.1 run.

| CPU per scan, median | 3.0.0 | 3.0.1 |
|---|---:|---:|
| Scan with the panel open | 104 ms | 11 to 19 ms |
| Scan with the panel closed | 99 ms | 9 to 12 ms |
| Policy alone | 44 ms | 3 to 5 ms |

The range for 3.0.1 is across three runs; it moves with how many processes were born since the previous scan, each of which is read and parsed once. The uncached snapshot a Stop takes went the other way, from 22 ms to about 80 ms, because parsing moved into the process record.

On the main thread, an 8 second sample of the open panel spent 145 ms in `Panel.body` in 3.0.0, 141 ms of it inside `-[SMAppService status]`, and 3 ms in 3.0.1.

## 2026-11-18 structural discovery (3.0.0)

`scan-2026-11-18.json` is `BollardBench` (release) on macOS 27.2 with 788 processes, 25 sockets and 14 workloads, 15 samples.

| Stage | Median | p95 |
|---|---:|---:|
| Steady scan | 9.1 ms | 9.9 ms |
| Process table | 0.16 ms | 0.28 ms |
| Socket walk (TCP, UDP, Unix) | 1.5 ms | 1.7 ms |
| Policy | 6.0 ms | 6.2 ms |
| First scan, including `launchctl list` | 111 ms | |

The steady scan is slower than 2.2.0's 2.9 ms because policy now gives every process of the user's a role and parses command lines, and because more is shown and sampled. The earlier figures below describe 2.2.0, which read the kernel socket table when it could; that path is gone.

## 2026-11-09 native socket walk (2.2.0)

On macOS 27.2 the kernel returns an empty `pcblist_n` table to callers that are not platform binaries, so 2.2.0 spent about 92 ms of every scan spawning `lsof`. The scanner now reads the table when it has records and otherwise walks `proc_listallpids`, `PROC_PIDLISTFDS` and `PROC_PIDFDSOCKETINFO` in the C bridge, keeping TCP sockets in LISTEN. `lsof` is gone from the product and remains only as the oracle in the parity checks.

`scan-2026-11-09.json` is `BollardBench` (release) on the same Mac, 705 processes, 9 listeners, 6 workloads, 15 samples. The before figures are two runs of the lsof build recorded minutes earlier (173.5 and 169.6 ms first scan, 95.2 and 97.7 ms steady median). The after figures are the median across three runs, which agreed within 2%.

| Stage | Before (lsof) | After (walk) |
|---|---:|---:|
| Socket table | 91.6 to 94.9 ms | 0.57 ms |
| Steady scan, median | 95.2 to 97.7 ms | 2.9 ms |
| Steady scan, p95 | 100.8 to 106.5 ms | 4.2 ms |
| First scan, including `launchctl list` | 170 to 174 ms | 81 ms |
| Process table | 0.16 to 0.20 ms | 0.07 ms |

A bare walk takes 0.6 to 1 ms across 705 pids, of which 424 are inspectable and 281 are denied, with about 4,000 descriptors and 228 sockets. That is cheap enough that no cache was added. A cache would need invalidation on every socket open and close, which costs more than the walk.

Visibility matches `lsof`. Run as the same user, `lsof` shows only listeners owned by that user, and so does the walk. Root and other users' listeners are invisible to both because `proc_pidinfo` is denied for their processes. The parity check compared the two across 12 rounds and found the same nine listeners and owners.

## 2026-10-23 kernel tables (2.0.0)

`scan-2026-10-23.json` is `BollardBench` (release) on the development Mac under a load average near 180 from other work. 501 processes, 14 listeners, 9 workloads, 15 samples.

| Stage | Median | p95 |
|---|---:|---:|
| Process table, `KERN_PROC_ALL` | 0.32 ms | 0.86 ms |
| Socket table, `net.inet.tcp.pcblist_n` | 0.22 ms | 0.31 ms |
| Uncached full snapshot (args, path, cwd, identity for every own process) | 10.4 ms | 28.8 ms |
| Policy (grouping, lanes, cautions) | 7.5 ms | 10.3 ms |
| Steady scan, cached details, sampled members only | 9.7 ms | 15.5 ms |
| First scan, including `launchctl list` | 113 ms | |

What changed from the 2026-10-04 pass: per-process `proc_pidinfo` and descriptor enumeration are replaced by two table reads; executable path, arguments and identity are read once per process generation; socket ownership is confirmed through descriptors only the first time a socket handle is seen; memory and CPU are sampled only for displayed trees; command lines are lowercased once and searched with `memmem` (the generic Swift search cost about 1 s per scan on long Java and browser command lines). The old scanner inspected only recognisable workloads; the new one accounts for every listener on the machine, so the two are not directly comparable, but the steady-state figure is lower while covering more.

## 2026-10-04 native discovery pass (1.1.x)

Paired batches of 15 scans alternated before and after replacing `lsof` and `launchctl` subprocesses with libproc calls: 183.86 ms median before, 17.41 ms after. Distributions in `scan-comparison.json`; a 60-second closed-menu CPU sample is in `idle-sample.json`.
