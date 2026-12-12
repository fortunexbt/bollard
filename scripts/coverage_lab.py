#!/usr/bin/env python3
"""Exercise local discovery with disposable workloads. Run on macOS with python3 -B scripts/coverage_lab.py."""

import argparse
import contextlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path


@dataclass
class Fixture:
    label: str
    kind: str
    transport: str
    command: list
    source: str = ""
    socket: str = ""
    nonweb: bool = False


class LabError(Exception):
    pass


def fixtures():
    python = [sys.executable, "-I", "-B", "-S"]
    yield Fixture("Python HTTP", "Python HTTP", "tcp", python + ["-m", "http.server", "0", "--bind", "127.0.0.1"])
    yield Fixture("Python UDP", "Python", "udp", python + ["receiver.py"],
                  "import socket,time\ns=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)\n"
                  "s.bind(('127.0.0.1',0))\ntime.sleep(90)\n")
    # A finite job and its worker stay alive until the lab releases their private pipe.
    yield Fixture("Python job", "Python", "quiet", python + ["job.py"], """\
import hashlib, subprocess, sys
if len(sys.argv) > 1:
    print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())
else:
    with subprocess.Popen([sys.executable, "-I", "-B", "-S", "job.py", "worker"], stdin=subprocess.PIPE) as child:
        sys.stdin.buffer.read()
        child.communicate(b"one local input")
    sys.exit(child.returncode)
""")
    yield Fixture("Node HTTP", "Node.js", "tcp", ["node", "site.cjs"],
                  "require('node:http').createServer((req,res)=>res.end('lab')).listen(0,'127.0.0.1');\n")
    yield Fixture("Node MCP", "MCP server", "tcp", ["node", "control-mcp.js"],
                  "require('node:net').createServer(s=>s.end()).listen(0,'127.0.0.1');\n", nonweb=True)
    yield Fixture("Lua job", "Lua", "quiet", ["lua", "worker.lua"], "io.read('*a')\n")
    yield Fixture("Deno HTTP", "Deno", "tcp",
                  ["deno", "run", "--cached-only", "--no-config", "--no-lock", "--no-prompt",
                   "--allow-net=127.0.0.1", "site.js"],
                  "Deno.serve({hostname:'127.0.0.1',port:0},()=>new Response('lab'));\n")
    yield Fixture("Bun HTTP", "Bun", "tcp", ["bun", "--no-install", "site.js"],
                  "Bun.serve({hostname:'127.0.0.1',port:0,fetch(){return new Response('lab')}});\n")
    yield Fixture("PHP HTTP", "PHP", "tcp", ["php", "-n", "-S", "127.0.0.1:0", "-t", "public"])
    yield Fixture("Ruby Unix", "Ruby", "unix", ["ruby", "--disable-gems", "local.rb"],
                  "require 'socket'\ns=UNIXServer.new(File.expand_path('local.sock'))\nsleep 90\n", "local.sock")
    yield Fixture("Perl job", "Perl", "quiet", ["perl", "worker.pl"], "sleep 90;\n")
    yield Fixture("Uvicorn", "Uvicorn", "tcp",
                  ["uvicorn", "example:app", "--host", "127.0.0.1", "--port", "0", "--lifespan", "off"])
    yield Fixture("Caddy", "Caddy", "tcp", ["caddy", "run", "--config", "site.json"], json.dumps({
        "admin": {"disabled": True},
        "apps": {"http": {"servers": {"lab": {
            "listen": ["127.0.0.1:0"], "automatic_https": {"disable": True},
            "routes": [{"handle": [{"handler": "static_response", "body": "lab"}]}],
        }}}},
    }))
    yield Fixture("PostgreSQL", "PostgreSQL", "unix",
                  ["postgres", "-c", "listen_addresses=", "-c", "unix_socket_permissions=0700",
                   "-c", "autovacuum=off"], socket=".s.PGSQL.5432")


def environment(directory):
    return {
        "HOME": str(directory), "TMPDIR": str(directory), "LC_ALL": "C", "TZ": "UTC",
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
        "XDG_DATA_HOME": str(directory / "data-local"), "XDG_CONFIG_HOME": str(directory / "config"),
        "XDG_CACHE_HOME": str(directory / "cache"), "PYTHONDONTWRITEBYTECODE": "1", "PYTHONNOUSERSITE": "1",
        "DENO_NO_UPDATE_CHECK": "1", "DENO_DIR": str(directory / "deno-cache"), "DO_NOT_TRACK": "1",
        "BUN_INSTALL_CACHE_DIR": str(directory / "bun-cache"), "BUN_DISABLE_TRANSPILER_CACHE": "1",
    }


def run(command, directory, *, no_matches=False):
    result = subprocess.run(command, cwd=directory, env=environment(directory), stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=30)
    if no_matches and result.returncode == 1 and not result.stdout and not result.stderr:
        return ""
    if result.returncode or (no_matches and result.stderr):
        raise LabError(f"{Path(command[0]).name} did not return a clean result (exit {result.returncode})")
    return result.stdout.decode("utf-8", errors="replace")


def prepare(tool, directory):
    executable = shutil.which(tool.command[0])
    if not executable:
        return None
    directory.mkdir(mode=0o700)
    if tool.source:
        (directory / tool.command[-1]).write_text(tool.source)
    if tool.label == "PHP HTTP":
        (directory / "public").mkdir()
    elif tool.label == "Uvicorn":
        (directory / "example.py").write_text(
            "async def app(scope, receive, send):\n"
            "    await send({'type':'http.response.start','status':200})\n"
            "    await send({'type':'http.response.body','body':b'lab'})\n")
    elif tool.label == "PostgreSQL":
        initdb = Path(executable).resolve().with_name("initdb")
        if not initdb.is_file():
            raise LabError("PostgreSQL found without its matching initdb")
        # No inherited PG* settings. Both initdb and postgres are pinned to this new cluster.
        data = directory / "data"
        run([initdb, "-D", data, "--auth=reject", "--no-sync", "--locale=C", "--encoding=UTF8"], directory)
        return [executable, "-D", data, "-c", f"unix_socket_directories={directory}", *tool.command[1:]]
    return [executable, *tool.command[1:]]


def start(command, directory, pipe=False):
    return subprocess.Popen(command, cwd=directory, env=environment(directory), start_new_session=True,
                            stdin=subprocess.PIPE if pipe else subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def reap(child, database=False):
    # Only Popen handles for our direct, unreaped children. Never signal a process group or a PID from a scan.
    if child.poll() is not None:
        return
    if child.stdin:
        child.stdin.close()
    else:
        child.send_signal(signal.SIGINT if database else signal.SIGTERM)
    try:
        child.wait(timeout=8)
    except subprocess.TimeoutExpired:
        child.kill()
        child.wait(timeout=8)
        raise LabError("A fixture required forced cleanup")
    if (database or child.stdin) and child.returncode != 0:
        raise LabError("A supervised worker tree did not shut down cleanly")


def endpoints(children, root):
    if any(child.poll() is not None for child in children):
        failed = [tool.label for child, (tool, _) in children.items() if child.returncode is not None]
        raise LabError("Fixture exited early: " + ", ".join(failed))
    pids = ",".join(str(child.pid) for child in children)
    found = {child.pid: set() for child in children}
    for transport, options in (("tcp", ["-iTCP", "-sTCP:LISTEN"]), ("udp", ["-iUDP"])):
        listing = run(["/usr/sbin/lsof", "-nP", "-a", "-p", pids, *options, "-Fpn"], root, no_matches=True)
        pid = None
        for line in listing.splitlines():
            if line.startswith("p"):
                pid = int(line[1:])
            if line.startswith("n"):
                match = re.fullmatch(r"n127\.0\.0\.1:(\d+)", line)
                if pid not in found or not match or not 1 <= int(match[1]) <= 65535:
                    raise LabError("Unexpected socket outside the loopback fixtures")
                found[pid].add((transport, int(match[1])))
    return found


def ready(children, root):
    # Quiet jobs and Unix-only groups enter discovery after Bollard's three-second settling period.
    deadline = time.monotonic() + 15
    time.sleep(3.2)
    while True:
        check_interrupted()
        found = endpoints(children, root)
        pending = []
        for child, (tool, directory) in children.items():
            sockets = found[child.pid]
            expected = [tool.transport] if tool.transport in ("tcp", "udp") else []
            if sockets and [kind for kind, _ in sockets] != expected:
                raise LabError(f"{tool.label} opened an unexpected network endpoint")
            if len(sockets) != len(expected) or (tool.socket and not (directory / tool.socket).is_socket()):
                pending.append(tool.label)
        if not pending:
            return found
        if time.monotonic() >= deadline:
            raise LabError("No matching fixture endpoint: " + ", ".join(pending))
        time.sleep(0.25)


def workers_of(child, directory):
    # Check real child workers using only parentage, without contacting any service.
    return {int(pid) for pid in run(["/usr/bin/pgrep", "-P", str(child.pid)], directory,
                                    no_matches=True).splitlines()}


def discrepancies(tool, directory, pid, sockets, rows):
    entries = [r for r in rows if r["pid"] == pid or pid in r["processes"]]
    if len(entries) != 1 or entries[0]["pid"] != pid or pid not in entries[0]["processes"]:
        return ["absent, grouped, or duplicated root"]
    row = entries[0]
    issues = []
    lane = "Servers" if sockets else "Background"
    for field, expected in (("section", lane), ("kind", tool.kind)):
        actual = row[field]
        if actual != expected:
            observed = actual if re.fullmatch(r"[a-zA-Z0-9 .&+-]{1,32}", actual) else "unknown"
            issues.append(f"{field} {observed} (expected {expected})")
    if {(l["transport"], l["port"], l["pid"], l["address"]) for l in row["listeners"]} != {
            (transport, port, pid, "127.0.0.1") for transport, port in sockets} or row["exposed"]:
        issues.append("socket ownership or binding")
    if tool.socket and str(directory / tool.socket) not in row["sockets"]:
        issues.append("Unix listener")
    target = next((f"http://localhost:{port}" for transport, port in sockets if transport == "tcp"), None)
    if row["url"] != (None if tool.nonweb else target):
        issues.append("preview target")
    return issues


interrupted = False


def interrupt(_number, _frame):
    global interrupted
    interrupted = True


def check_interrupted():
    if interrupted:
        raise LabError("Interrupted")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", nargs="?", type=Path,
                        default=Path(__file__).resolve().parents[1] / ".build/debug/Bollard")
    available = list(fixtures())
    parser.add_argument("--only", action="append", choices=sorted({t.label.split()[0].lower() for t in available}),
                        help="run only this tool (repeatable)")
    args = parser.parse_args()
    binary = args.binary.resolve()
    if sys.platform != "darwin" or os.geteuid() == 0:
        raise LabError("Requires a non-root macOS user")
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupt)
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="bollard-lab-", dir="/private/tmp") as tmp:
        root = Path(tmp)
        local = root / "Bollard"
        shutil.copyfile(binary, local)
        local.chmod(0o700)
        version = run([local, "--version"], root).strip()
        if not re.fullmatch(r"4\.0\.\d+", version):
            raise LabError("Expected a Bollard 4.0 binary")
        children = {}
        failed = 0
        premature = False
        with contextlib.ExitStack() as cleanup:
            for index, tool in enumerate(available):
                if args.only and tool.label.split()[0].lower() not in args.only:
                    continue
                check_interrupted()
                directory = root / str(index)
                command = prepare(tool, directory)
                if not command:
                    print(f"SKIP {tool.label} · executable unavailable")
                    continue
                child = start(command, directory, pipe=tool.label in {"Python job", "Lua job"})
                cleanup.callback(reap, child, tool.label == "PostgreSQL")
                children[child] = (tool, directory)
            if not children:
                raise LabError("No available tools")
            before = ready(children, root)
            workers = {child: workers_of(child, directory) for child, (tool, directory) in children.items()
                       if tool.label in {"PostgreSQL", "Python job"}}
            short = None
            if not args.only:
                short = start(["/bin/sleep", "2"], root)
                cleanup.callback(reap, short)
            # The CLI is a sibling of the fixtures, so Bollard treats the harness as an observer.
            rows = json.loads(run([local, "--json"], root))
            check_interrupted()
            if short:
                premature = any(short.pid == row["pid"] or short.pid in row["processes"] for row in rows)
                if premature:
                    print("MISS short job · appeared before the settling period")
                elif short.poll() is None:
                    print("PASS short job · hidden while still running")
                else:
                    print("SKIP short job · expired before comparison")
            if endpoints(children, root) != before:
                raise LabError("Fixture listeners changed during discovery")
            for child, (tool, directory) in children.items():
                issues = discrepancies(tool, directory, child.pid, before[child.pid], rows)
                extra = ""
                if child in workers:
                    stable = workers[child] & workers_of(child, directory)
                    if not stable or any([row["pid"] for row in rows if pid in row["processes"]] != [child.pid]
                                         for pid in stable):
                        issues.append("worker grouping")
                    extra = f" · {len(stable)} stable worker{'s' if len(stable) != 1 else ''}"
                if issues:
                    failed += 1
                    print(f"MISS {tool.label} · {', '.join(issues)}")
                else:
                    print(f"PASS {tool.label}{extra}")
    print(f"Bollard {version} · {len(children) - failed}/{len(children)} fixtures passed · cleaned up")
    return int(failed > 0 or premature)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except LabError as error:
        print(f"Lab stopped · {error}", file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        print(f"Lab stopped · {type(error).__name__}", file=sys.stderr)
        sys.exit(1)
