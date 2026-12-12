#!/usr/bin/env python3
"""Compare Bollard discovery with stable same-user sockets, apps and selected process samples."""

import argparse
import collections
import ctypes
import functools
import hashlib
import json
import os
import re
import socket
import subprocess
import sys
from pathlib import Path


Reference = collections.namedtuple("Reference", "tcp udp unix apps processes")
Listing = collections.namedtuple("Listing", "tcp udp unix apps members owners protected")
Process = collections.namedtuple("Process", "pid parent start name tty image bundle tool")
LANES = {"Servers", "Background", "Agents", "Agent commands", "Apps", "System & tools"}
RUNTIME = re.compile(
    r"(?:(?:pythonw?|pypy|node(?:js)?|ruby|perl|php|lua|julia)(?:-?\d+(?:\.\d+)*)?t?|bun|deno|Rscript|bash|zsh|sh|fish)",
    re.IGNORECASE,
)

# Exact executable basenames. A JVM or script interpreter alone cannot identify its workload.
TOOLS = {
    name: family
    for family, names in {
        "build/test": "swift-frontend swift-driver swift-build swift-test swiftc xcodebuild xctest "
                      "clang clang++ gcc g++ make gmake cmake ninja bazel bazelisk cargo rustc go",
        "database": "postgres postmaster redis-server valkey-server mysqld mariadbd mongod clickhouse-server",
        "game server": "bedrock_server valheim_server rustdedicated terrariaserver",
        "web server": "workerd caddy nginx httpd traefik",
    }.items()
    for name in names.split()
}


def run(*command):
    result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True)
    if result.returncode or result.stderr:
        if command[0] == "/usr/sbin/lsof" and result.returncode == 1 and not result.stdout and not result.stderr:
            return ""
        raise RuntimeError(f"{Path(command[0]).name} did not return a clean snapshot")
    return result.stdout.decode("utf-8", errors="replace")


def lsof(*filters):
    return run("/usr/sbin/lsof", "-nP", "-a", "-u", str(os.getuid()), *filters)


def ip_listeners(protocol):
    filters = ["-iTCP", "-sTCP:LISTEN"] if protocol == "tcp" else ["-iUDP"]
    text = lsof(*filters, "-Fpdn")
    sockets = collections.defaultdict(set)
    pid, device, names = None, None, 0
    for line in text.splitlines():
        if line.startswith("p"):
            pid = int(line[1:])
        elif line.startswith("f"):
            device = None
        elif re.fullmatch(r"d0x[0-9a-fA-F]+", line):
            device = int(line[1:], 16)
        elif line.startswith("n"):
            names += 1
            if protocol == "udp" and ("->" in line or line.endswith((":*", ":0"))):
                continue
            port = int(line.rsplit(":", 1)[-1])
            if not pid or not 1 <= port <= 65535:
                raise ValueError("Invalid listener")
            handles = sockets[pid, port]
            if device:
                handles.add(device)
    if text and not names:
        raise ValueError("Missing listener records")
    return sockets


def path_id(path):
    return hashlib.sha256(path.encode("utf-8")).digest()


def unix_sockets():
    # lsof exposes the same socket handle as netstat's Address column. Only netstat exposes
    # SO_ACCEPTCONN, which distinguishes a listener from a connected copy of the same path.
    try:
        records = lsof("-U", "-Fpd")
        lines = run("/usr/sbin/netstat", "-anv", "-f", "unix").splitlines()
    except (OSError, RuntimeError):
        return None
    holders = collections.defaultdict(set)
    pid = None
    for line in records.splitlines():
        if line.startswith("p"):
            pid = int(line[1:])
        elif re.fullmatch(r"d0x[0-9a-fA-F]+", line):
            if not pid:
                return None
            handle = int(line[1:], 16)
            if handle:
                holders[handle].add(pid)
    if records and not holders:
        return None
    columns = ("Address Type Recv-Q Send-Q Inode Conn Refs Nextref rxbytes txbytes rhiwat shiwat "
               "process:pid state options gencnt flags flags1 usecnt rtncnt fltrs Addr")
    if len(lines) < 2 or lines[1].split() != columns.split():
        return None
    sockets = collections.defaultdict(set)
    matched = 0
    for line in lines[2:]:
        fields = line.split(None, 12)
        if len(fields) != 13 or not re.fullmatch(r"[a-fA-F0-9]+", fields[0]):
            return None
        handle = int(fields[0], 16)
        if handle not in holders:
            continue
        matched += 1
        # Both the executable name and the socket path can contain spaces.
        record = re.match(r".*?:\d+\s+\S+\s+([0-9a-fA-F]+)\s+(?:\S+\s+){5}\S+\s*(.*)$", fields[12])
        if not record:
            return None
        options, path = record.groups()
        if not path:
            continue
        if int(options, 16) & socket.SO_ACCEPTCONN:
            category = "scratch" if "/var/folders/" in path else "listener"
        elif int(fields[5], 16) == 0:
            category = "bound"
        else:
            continue
        sockets[category, path_id(path)].update((pid, handle) for pid in holders[handle])
    return sockets if matched or not holders else None


def foreground_apps():
    # The textual Launch Services listing includes the process version as well as its PID.
    try:
        text = run("/usr/bin/lsappinfo", "-currentSession", "list")
    except (OSError, RuntimeError):
        return None
    entries = re.findall(
        r'^\s*pid\s*=\s*(\d+)\s+token=\[[^\]\n]*\buid:(\d+),[^\]\n]*\bpV:(\d+)\][^\n]*\btype="Foreground"',
        text, re.MULTILINE,
    )
    if not entries or len(entries) != text.count('type="Foreground"'):
        return None
    return {(int(pid), version) for pid, uid, version in entries if int(uid) == os.getuid()}


@functools.lru_cache(maxsize=1)
def pidpath_function():
    try:
        return ctypes.CDLL("/usr/lib/libproc.dylib").proc_pidpath
    except (OSError, AttributeError):
        return None


def kernel_path(pid):
    # Re-read the executable in each reference snapshot. A process can exec without changing PID.
    read = pidpath_function()
    if read is None:
        return ""
    buf = ctypes.create_string_buffer(4096)
    return os.fsdecode(buf.value) if read(pid, buf, len(buf)) > 0 else ""


def process_sample():
    # ucomm is the kernel executable name. No argument or environment fields are requested.
    try:
        text = run("/bin/ps", "-U", str(os.getuid()), "-o",
                   "pid=,ppid=,uid=,lstart=,etime=,state=,tty=,ucomm=")
    except (OSError, RuntimeError):
        return None
    candidates = set()
    for line in text.splitlines():
        fields = line.split(None, 11)
        if len(fields) != 12:
            return None
        pid, parent, uid = map(int, fields[:3])
        age, state, tty, name = fields[8:]
        if uid != os.getuid() or pid == os.getpid() or state.startswith("Z"):
            continue
        if not re.fullmatch(r"(?:\d+-)?(?:\d+:)?\d+:\d\d", age):
            return None
        if re.fullmatch(r"(?:0+-)?(?:0+:)?0+:0\d", age):
            continue
        path = kernel_path(pid)
        outer, marker, _ = path.partition(".app/")
        candidates.add(Process(pid, parent, tuple(fields[3:8]), name.strip(), tty,
                               path_id(path) if path else None, path_id(outer) if marker else None,
                               TOOLS.get(os.path.basename(path).lower())))
    return candidates if text else None


def runtime_processes(processes):
    return {p.pid: p.parent for p in processes if p.tty == "??" and RUNTIME.fullmatch(p.name)}


def simulator_processes(processes):
    # Independent reference, from the process table alone. Include the launcher
    # and require an unbroken same-user chain surviving both observations.
    roots = {p.pid for p in processes if p.name == "launchd_sim"}
    children = collections.defaultdict(list)
    for p in processes:
        children[p.parent].append(p.pid)
    result = {}
    for root in roots:
        pending = [root]
        while pending:
            pid = pending.pop()
            if pid in result or (pid != root and pid in roots):
                continue
            result[pid] = root
            pending.extend(children[pid])
    return result


def bundle_descendants(processes, apps):
    # Follow only unbroken chains of stable same-bundle processes. A registered nested app is
    # a separate root, even if its executable is in the very same outer bundle.
    by_pid = {p.pid: p for p in processes}
    children = collections.defaultdict(list)
    for p in processes:
        children[p.parent].append(p)
    roots = {pid for pid, _ in apps}
    result = {}
    for root in roots:
        if root not in by_pid or not by_pid[root].bundle:
            continue
        pending = [root]
        while pending:
            for child in children[pending.pop()]:
                if child.pid in roots or child.pid in result or child.bundle != by_pid[root].bundle:
                    continue
                result[child.pid] = root
                pending.append(child.pid)
    return result


def snapshot(binary):
    rows = json.loads(run(binary, "--json"))
    result = Listing({}, {}, set(), set(), {}, collections.defaultdict(set), set())
    for row in rows:
        section = row["section"] if row["section"] in LANES else "Other"
        root = int(row["pid"])
        if section == "Apps":
            result.apps.add(root)
        if row.get("blocked"):
            result.protected.add(root)
        for pid in [root, *row["processes"]]:
            result.members[int(pid)] = section
            result.owners[int(pid)].add(root)
        for listener in row["listeners"]:
            pid = int(listener["pid"])
            owners = {"tcp": result.tcp, "udp": result.udp}[listener["transport"]]
            owners[pid, int(listener["port"])] = (section, pid != root)
        result.unix.update(path_id(path) for path in row["sockets"])
    return result


@functools.lru_cache(maxsize=256)
def executable(pid):
    # A kernel executable path avoids process titles, which may contain arguments.
    path = kernel_path(pid)
    name = os.path.basename(path)
    return (name if re.fullmatch(r"[\w .()+-]{1,80}", name) else "unknown", ".app/" in path)


def ratio(found, total):
    return f"{found}/{total} ({found / total:.1%})" if total else "no stable sample"


def stable_sockets(before, after):
    if before is None or after is None:
        return None
    stable = {}
    for pair in before.keys() & after.keys():
        shared = before[pair] & after[pair]
        if shared or not before[pair] or not after[pair]:
            stable[pair] = shared
    return stable


def stable_set(before, after):
    return None if before is None or after is None else before & after


def missing_examples(kind, missing):
    examples = collections.defaultdict(list)
    for pid, reason in missing:
        examples[executable(pid)[0], reason].append(pid)
    ordered = sorted(examples.items(), key=lambda item: (-len(item[1]), item[0]))
    for (name, reason), pids in ordered[:8]:
        print(f"    Missing {kind} · {len(pids)} {name} · {reason} · example PID {min(pids)}")
    if len(ordered) > 8:
        print(f"    {len(ordered) - 8} more executable/reason groups omitted")


def report_ip(protocol, owners, members, stable):
    exact = stable.keys() & owners.keys()
    ports = {port for _, port in stable}
    listed_ports = {port for _, port in owners}
    grouped = collections.Counter()
    agent_tools = collections.Counter()
    lanes = collections.Counter()
    for pair in exact:
        lane, child = owners[pair]
        lanes[lane] += 1
        if child:
            grouped[lane] += 1
            if lane == "Agents":
                name = executable(pair[0])[0].lower()
                if name.startswith("python"):
                    name = "python"
                agent_tools[name if name in {"node", "python", "bun", "deno", "workerd"} else "other"] += 1
    print(f"  {protocol} PID/port {ratio(len(exact), len(stable))}  ·  ports {ratio(len(ports & listed_ports), len(ports))}")
    if lanes:
        print("    " + "  ·  ".join(f"{lane} {n} ({grouped[lane]} grouped)" for lane, n in sorted(lanes.items())))
    if agent_tools:
        counts = ", ".join(f"{n} {name}" for name, n in sorted(agent_tools.items()))
        print(f"    {protocol} pairs grouped under agents · {counts}")
    shared = {(port, handle) for pid, port in exact for handle in stable[pid, port]}
    missing = []
    for pid, port in sorted(stable.keys() - exact):
        if any((port, handle) in shared for handle in stable[pid, port]):
            reason = "shared socket counted under another PID"
        elif pid in members:
            reason = f"PID in {members[pid]} without this listener"
        else:
            reason = "different owner" if port in listed_ports else "unlisted"
        missing.append((pid, reason))
    missing_examples(protocol, missing)


def report(version, data, reference):
    print(f"Bollard {version}")
    report_ip("TCP", data.tcp, data.members, reference.tcp)
    report_ip("UDP", data.udp, data.members, reference.udp)
    if reference.unix is None:
        print("  Unix socket reference unavailable")
    else:
        paths = {path: owners for (kind, path), owners in reference.unix.items() if kind == "listener"}
        scratch = sum(kind == "scratch" for kind, _ in reference.unix)
        bound = {path for kind, path in reference.unix if kind == "bound"}
        print(f"  Unix listener paths {ratio(len(data.unix & paths.keys()), len(paths))} · {scratch} scratch excluded")
        print(f"  Other bound Unix paths {ratio(len(data.unix & bound), len(bound))} · outside listener scope")
        missing = []
        for path in paths.keys() - data.unix:
            pid = min(pid for pid, _ in paths[path])
            missing.append((pid, data.members.get(pid, "unlisted PID")))
        missing_examples("Unix", missing)
    if reference.apps is None:
        print("  Foreground apps unavailable")
    else:
        apps = {pid for pid, _ in reference.apps}
        print(f"  Foreground app rows {ratio(len(apps & data.apps), len(apps))}")
        missing_examples("app", ((pid, data.members.get(pid, "unlisted PID")) for pid in apps - data.apps))
    if reference.processes is None:
        print("  Interpreter, developer tool and bundle descendant samples unavailable")
    else:
        runtimes = runtime_processes(reference.processes)
        detached = {pid for pid, parent in runtimes.items() if parent == 1}
        print(f"  No-TTY interpreter PIDs {ratio(len(runtimes.keys() & data.members.keys()), len(runtimes))}"
              f" · launchd-parented {ratio(len(detached & data.members.keys()), len(detached))}")
        missing = []
        for pid in runtimes.keys() - data.members.keys():
            parent = runtimes[pid]
            reason = "launchd-parented" if parent == 1 else f"parent in {data.members.get(parent, 'no row')}"
            if executable(pid)[1]:
                reason += ", bundled runtime"
            missing.append((pid, reason))
        missing_examples("runtime", missing)
        report_tools(data, reference.processes, reference.apps)


def report_tools(data, processes, apps):
    devices = simulator_processes(processes)
    found = devices.keys() & data.members.keys()
    protected = sum(data.owners[pid] == {devices[pid]} and devices[pid] in data.protected
                    and data.members[pid] == "System & tools" for pid in found)
    print(f"  Simulator PIDs {ratio(len(found), len(devices))}"
          f" · grouped once under protected launcher {ratio(protected, len(devices))}")
    opaque = sum(not p.image for p in processes)
    if opaque:
        print(f"  Stable PIDs excluded from path-based samples · {opaque} with no executable path")
    if processes and opaque == len(processes):
        print("  Developer tool and bundle descendant samples unavailable")
        return
    tools = {p.pid: p.tool for p in processes if p.tool}
    shown = tools.keys() & data.members.keys()
    print(f"  Named developer tool PIDs {ratio(len(shown), len(tools))}")
    total = collections.Counter(tools.values())
    found = collections.Counter(tools[pid] for pid in shown)
    if total:
        print("    " + "  ·  ".join(f"{group} {found[group]}/{n}" for group, n in sorted(total.items())))
    missing_examples("tool", ((pid, tools[pid]) for pid in tools.keys() - shown))
    if apps is None:
        print("  Foreground bundle descendants unavailable")
        return
    descendants = bundle_descendants(processes, apps)
    listed = descendants.keys() & data.members.keys()
    grouped = sum(descendants[pid] in data.apps and descendants[pid] in data.owners[pid] for pid in listed)
    repeated = sum(len(data.owners[pid]) > 1 for pid in listed)
    print(f"  Foreground bundle descendants {ratio(len(listed), len(descendants))}"
          f" · {grouped} under app · {len(listed) - grouped} elsewhere · {repeated} in multiple rows")
    missing_examples("descendant", ((pid, "unlisted PID") for pid in descendants.keys() - listed))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path, nargs="+", help="one or more local Bollard executables")
    binaries = [path.resolve() for path in parser.parse_args().binary]
    versions = [run(binary, "--version").strip() for binary in binaries]
    if not all(re.fullmatch(r"\d+\.\d+\.\d+([+-][\w.-]+)?", v) for v in versions):
        raise ValueError("Unexpected version")
    processes = process_sample()
    apps = foreground_apps()
    unix = unix_sockets()
    udp = ip_listeners("udp")
    tcp = ip_listeners("tcp")
    measurements = [snapshot(binary) for binary in binaries]
    tcp_after = ip_listeners("tcp")
    udp_after = ip_listeners("udp")
    reference = Reference(
        stable_sockets(tcp, tcp_after),
        stable_sockets(udp, udp_after),
        stable_sockets(unix, unix_sockets()),
        stable_set(apps, foreground_apps()),
        stable_set(processes, process_sample()),
    )
    changed_tcp = len(tcp.keys() | tcp_after.keys()) - len(reference.tcp)
    changed_udp = len(udp.keys() | udp_after.keys()) - len(reference.udp)
    print(f"Same-user sample · excluded {changed_tcp} changing TCP and {changed_udp} changing UDP pairs")
    for version, data in zip(versions, measurements):
        report(version, data, reference)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, KeyError, ValueError, TypeError) as error:
        # CLI output may contain private arguments. Do not echo it in a diagnostic.
        print(f"Coverage unavailable ({type(error).__name__}). Check binaries and system tools.", file=sys.stderr)
        sys.exit(1)
