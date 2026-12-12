# Measuring discovery coverage

Run from the repository root on the Mac being measured. Give the check one or more local Bollard executables. The second command runs the parser tests with synthetic data only.

```sh
python3 -B scripts/coverage.py /Applications/Bollard.app/Contents/MacOS/Bollard .build/debug/Bollard
python3 -B scripts/test_coverage.py -v
```

The check takes independent system snapshots before and after the binaries report their rows. Each version is compared with the same stable sample. No network requests, port probes, Apple events, signals or workload changes are needed. The check writes no snapshots. It reports counts and a bounded set of missing executable names and example PIDs. Commands, paths, socket handles and connection endpoints stay out of the report.

## What each measure covers

- **TCP and UDP** count distinct same-user PID and local port pairs from `lsof`. TCP must be listening. UDP must have a bound port and no peer. A pair must appear in both snapshots with at least one common socket handle when available. IPv4 and IPv6 records count once per pair. Shared sockets attributed to a different process are identified separately and count as misses in the exact PID comparison. The port count measures distinct stable port numbers represented anywhere in the output.
- **Lane totals** count exact TCP or UDP pairs. A grouped pair belongs to a process below the row’s root. A listener grouped into an agent row contributes to socket coverage even if it is hard to find as a server.
- **Unix listener paths** use `lsof` socket handles for the current UID and the `options` column of macOS `netstat -anv -f unix` to require `SO_ACCEPTCONN`. The same named path, handle and at least one owner must survive both snapshots. The CLI reports paths without per-socket PIDs, so the numerator compares distinct path hashes in memory. An omitted path’s example PID is one holder. Connected copies and unnamed sockets are excluded. The report counts scratch listeners under `/var/folders/` separately, matching the scanner’s exclusion. Other bound, unconnected Unix paths without the listen flag are shown separately for context.
- **Foreground app rows** compare current-user foreground processes from `lsappinfo -currentSession list`, stable by PID and process version, with the Apps lane’s root PIDs. This excludes background services and menu extras.

## Process samples

Each sample counts same-user, non-zombie processes at least ten seconds old. Both snapshots must agree on PID, parent PID, start time to the second, terminal, kernel executable name and a hash of the executable path when available. The process table comes from `ps` and paths from `proc_pidpath`. Processes with unreadable paths can still qualify for the interpreter sample. They are counted separately as exclusions from the other two samples. Re-executing the same binary between reads can be invisible to this comparison.

A PID counts as represented if it appears as a row root or member. A process can qualify for several measures, so their counts should not be added.

- **No-TTY interpreter PIDs** cover common scripting runtimes and shells with no controlling terminal. This includes app helpers. A parent of PID 1 can indicate either a launched service or an adopted child.
- **Simulator PIDs** compare stable runtime processes with the rows in which they appear. The grouping count requires one occurrence under a protected Simulator launcher.
- **Named developer tool PIDs** use the exact, case-insensitive executable basenames in `TOOLS` in [coverage.py](../../scripts/coverage.py). This includes terminal and background processes. Families include build and test programs such as `swift-frontend` and `xctest`, databases, dedicated game servers and web servers. Only families present in the sample get a subtotal. Names alone cannot establish what a generic JVM, script runner, renamed binary or custom compiled program is doing. For example, a Java-based Minecraft server falls outside this named sample.
- **Foreground bundle descendants** require a stable foreground app root and an unbroken chain of stable processes in the same outermost `.app` directory. Another foreground app starts its own chain. The report separates descendants listed under that app from those represented elsewhere, such as an agent with its own row. The multiple-row count overlaps these totals. A missing descendant is absent from every row. Detached services, unbundled tools, paths outside the app, menu extras without a foreground root and chains interrupted by a shell or missing process fall outside this measure.

These figures describe one local sample. They do not measure other users’ work, browser tabs, page availability, every possible runtime, or a workload’s suitability for stopping. A missing or unrecognised system listing is reported as unavailable. An empty denominator is reported as no stable sample.

## Local check on 12 December 2026

A paired 3.2 and 4.0 development run on one Mac produced the following counts. Both versions saw all 13 stable TCP owner/port pairs and six foreground application roots. 4.0 saw 8 of 8 UDP pairs (3.2 saw 2), 101 of 101 eligible Unix listener paths (3.2 saw 9) and 395 of 395 interpreter PIDs without a terminal (3.2 saw 385). It grouped 245 of 245 Simulator processes once under their protected launcher. Six scratch listeners and two non-listening paths were outside the Unix measure.

To exercise individual programs, use `python3 -B scripts/coverage_lab.py .build/debug/Bollard`. It starts and removes its own temporary examples. In this environment 14 long-running cases passed, including a Python worker tree, Node HTTP and MCP, Uvicorn, Bun, Deno, Caddy, a Ruby Unix socket and PostgreSQL workers. Programs absent from the host are reported separately. A short job can exit before the snapshot.
