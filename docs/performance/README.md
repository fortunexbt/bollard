# Discovery performance

## 2026-12-23 · Closed panel and transcripts (4.2.8)

Measured on an M4 with 24 GB, at a load average of 100 to 930 from other work.

**Scans while closed.** The installed 4.2.7 used 2.14 and 2.44% CPU over two windows with the panel closed, against 0.5% on the quieter days below. Every exit of a listed process started a scan. A harness ran each rule over the same kind of 61 s window:

| | Every exit | Servers only, shared |
|---|---:|---:|
| Scans in 61 s | 7 / 6 | 2 / 2 |
| CPU | 0.45 / 0.51% | 0.19 / 0.25% |

**Refresh behind a hidden panel.** The real panel view and store in a window that was never ordered in, three alternating rounds of 20 refreshes. Views were told about 22 of 22 scans before and none after.

| | Before | After |
|---|---:|---:|
| Main thread CPU per refresh, median of each round | 9.5 / 12.6 / 6.1 ms | 1.2 / 2.0 / 0.6 ms |

**First transcript read for Previews.** `BollardBench`, release, five alternating rounds, median.

| | Before | After |
|---|---:|---:|
| CPU | 700 ms | 251 ms |
| Peak footprint | 96.8 MB | 23.2 MB |

The scan itself did not change: 32.1 and 31.1 ms closed, 37.8 and 38.7 ms steady.

## 2026-12-17 · Idle footprint after the one-shot work (4.2.7)

Measured with `scripts/measure-usage.c` over 60 s windows after a 100 s warm-up, with the panel closed. The signed 4.2.5 and 4.2.6 apps and a 4.2.7 release build took turns on the same Mac. CPU is percent of one core.

| Load average | 4.2.5 | 4.2.6 | 4.2.7 |
|---|---:|---:|---:|
| 200 to 450, four rounds of two | 0.63 to 0.97% | 0.78 to 1.82% | |
| 45 to 85, two rounds of three | 0.53 / 0.91% | 0.71 / 0.97% | 0.47 / 0.61% |

Memory footprint stayed at 38 to 48 MB for all three.

4.2.6 used more CPU than 4.2.5 in every round. A 60 s `sample` of the idle app put the extra work in two places:

- **Parallel reads of new processes.** Steady scans spread the processes born since the last scan across every core (116 ms a minute). A busy Mac starts dozens between scans, and waking every core for them cost more than it saved. Only a first scan reads in parallel now.
- **Other users' processes.** Each of the ~170 other users' processes took a `kern.proc.pid` call. Together those cost 2.1 to 2.3 ms per table read, as much as reading the user's 1,500. Each process's record is now kept for as long as it keeps its unique ID and exec generation. The fields that can change come from `PROC_PIDT_SHORTBSDINFO`, which costs 0.04 ms for all of them.

`bollard --json` over 30 paired runs at load 55: 4.2.5 took 390 ms median / 1,288 ms worst, 4.2.6 119 / 413 ms, and 4.2.7 112 / 241 ms.

## 2026-12-17 · One-shot `bollard --json` on a loaded Mac

MUTX runs `bollard --json` before it moves files to the Trash and gives up after 20 seconds. On 2026-12-16 the call took 2 to 13.5 seconds and once timed out. Every figure below was taken on the same Mac: 10 cores and 24 GB, a load average of 200 to 650, 1,450 to 1,550 processes and 20 of 21.5 GB of swap in use. That is normal for this machine.

Wall time of `--json`, measured from outside the process. "Paired" runs alternate the builds, so they share the same moments of load.

| | Before | After |
|---|---:|---:|
| Release, 10 runs in a row, median / worst | 0.324 / 0.532 s (installed 4.2.5) | 0.133 / 0.152 s |
| Debug, 10 runs in a row, median / worst | 0.816 / 1.930 s | 0.385 / 1.402 s |
| Release, 100 paired runs, median / p90 / worst | 558 / 1,552 / 71,551 ms (installed); 526 / 1,351 / 3,091 ms (`main` built the same way) | 177 / 620 / 2,510 ms |
| Release, runs over 1 s, of 100 | 18 (installed); 19 (`main`) | 3 |
| Debug, 40 paired runs, median / worst | 1,675 / 73,384 ms | 649 / 4,135 ms |
| Started while `kern.proc.all` was already blocked, 4 times | 3.1 s, 22.1 s, and over 60 s twice (killed) | 0.71 to 1.64 s |

The CPU a call uses stayed about the same, at 220 to 230 ms in release builds. The time went to waiting:

- **The kernel's process table.** `sysctl kern.proc.all`, which `ps` also uses, waits for every process that is part-way through exec, and on this Mac it stayed blocked for 4 seconds to 5 minutes at a time. Every slow call longer than a few seconds was waiting there. The table now comes from `proc_listallpids` and one `PROC_PIDTBSDINFO` read per process. During a 5-minute block that walk ran 754 times, with a median of 2 ms and a worst of 62 ms. Another user's process and a zombie still need the per-process kernel record. It blocked only on a process stuck in exec, and there was never more than one of those.
- **`launchctl list`.** It used 10 ms of CPU, but a first scan waited 90 to 190 ms for it to start and print. launchd now answers inside the process in 3 to 8 ms with the same PID and label pairs, and `launchctl` remains as a fallback. The live checks compare the two.
- **Reading every process one at a time.** A first scan reads each process the user owns, about 900 of them. These reads now run on every core.
- **Reading them twice.** If an exec happened during a scan, which it did in about one scan in three, the scan started again from nothing. The second pass now reuses what the first one read.

[Release-mode benchmark](scan-2026-12-17.json), compared with `main` built the same way, two runs each, CPU on the scanning thread:

| | `main` | This change |
|---|---:|---:|
| First scan | 311 / 165 ms | 68 / 81 ms |
| Process table, median | 1.2 / 1.3 ms | 6.3 / 6.3 ms |
| Steady scan, median | 37.6 / 35.5 ms | 36.8 / 38.4 ms |
| Scan with the panel closed, median | 33.8 / 29.9 ms | 39.0 / 40.4 ms |

The process table costs about 5 ms more per scan because it is now one call per process. With the panel closed the app scans every 30 seconds, so that is about 0.02% of a core. With the panel open it scans every 2 to 10 seconds, so the cost is at most about 0.25%. The closed-panel median rose by more than the table explains, but the steady scan, which does the same table read, did not. At this load a single scan's CPU varied from 20 to 87 ms within one run, so neither difference is clear of noise. `scripts/measure-usage.c` was not run because another copy of the app was already running and using the same bundle identifier.

Some delay is left over. Under this load the scheduler sometimes leaves the process waiting for a few hundred milliseconds, even when it uses less than 10 ms of CPU. Another user's process still needs the per-process kernel record. In 1.1 million of those calls over 10 minutes, including a 40-second `ps` stall, the worst took 1.4 s, and every slow call was on a settled daemon.

The process readings list ran `ps`, which blocks in the same place, and once took 40.9 s while simulator processes were stuck mid-launch. Its 3-second timeout couldn't stop it: a process blocked in the kernel ignores SIGTERM until the call returns, and `Native.output` waited for it to exit. Each refresh of the open list then started another `ps`. Now:

- `Native.output` returns at its deadline, leaves the stuck child to a background thread, and won't start the same command again until that child has exited.
- The readings list measures the user's own processes through libproc, with CPU calculated as a rate since the previous reading, as Activity Monitor does.
- `ps` runs as root, so it still measures system processes. Those rows are added when it answers in time.
- If `ps` misses its deadline, the list keeps its last readings instead of showing an error.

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
