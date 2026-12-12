"""Synthetic inputs only. Run with python3 -B scripts/test_coverage.py."""

import importlib.util
import io
import json
import os
import socket
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("bollard_coverage", Path(__file__).with_name("coverage.py"))
coverage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(coverage)


class CoverageTests(unittest.TestCase):
    def test_ip_owners_and_unconnected_udp(self):
        names = "p11\nf3\nd0x1\nn*:3000\nf4\nd0x2\nn[::1]:3000\np12\nf3\nd0x1\nn*:3000\n"
        with patch.object(coverage, "lsof", return_value=names):
            self.assertEqual(coverage.ip_listeners("tcp"), {(11, 3000): {1, 2}, (12, 3000): {1}})
        names += "f5\nd0x3\nn*:5353->127.0.0.1:8000\nf6\nn*:*" + "\nf7\nn*:0\n"
        with patch.object(coverage, "lsof", return_value=names):
            self.assertEqual(coverage.ip_listeners("udp"), {(11, 3000): {1, 2}, (12, 3000): {1}})

    def test_changed_owners_and_rebound_sockets(self):
        before = {(11, 3000): {11}, (11, 3001): {33, 44}, (12, 3002): {55}}
        after = {(11, 3000): {22}, (11, 3001): {44}, (13, 3002): {55}}
        self.assertEqual(coverage.stable_sockets(before, after), {(11, 3001): {44}})
        self.assertIsNone(coverage.stable_sockets(None, after))
        self.assertEqual(coverage.ratio(0, 0), "no stable sample")

    def test_unix_handle_join_excludes_other_users_and_connected_copies(self):
        header = ("Active LOCAL (UNIX) domain sockets\nAddress Type Recv-Q Send-Q Inode Conn Refs Nextref "
                  "rxbytes txbytes rhiwat shiwat process:pid state options gencnt flags flags1 usecnt rtncnt fltrs Addr\n")

        def entry(handle, path, options=socket.SO_ACCEPTCONN, peer=0):
            return (f"{handle:x} stream 0 0 0 {peer:x} 0 0 0 0 0 0 App With Spaces:101 00000 "
                    f"{options:08x} 12 0 0 1 1 0 {path}\n")

        listing = header + "".join([
            entry(1, "/tmp/site socket", socket.SO_ACCEPTCONN | socket.SO_REUSEADDR),
            entry(2, "/tmp/site socket", 0, peer=42),
            entry(3, "/var/folders/temporary"),
            entry(4, "/tmp/bound", 0),
            entry(5, ""),
            entry(6, "/tmp/other-user"),
        ])
        handles = "p101\nf1\nd0x1\nf2\nd0x2\nf3\nd0x3\nf4\nd0x4\nf5\nd0x5\np102\nf8\nd0x1\n"
        with patch.object(coverage, "lsof", return_value=handles), patch.object(coverage, "run", return_value=listing):
            self.assertEqual(coverage.unix_sockets(), {
                ("listener", coverage.path_id("/tmp/site socket")): {(101, 1), (102, 1)},
                ("scratch", coverage.path_id("/var/folders/temporary")): {(101, 3)},
                ("bound", coverage.path_id("/tmp/bound")): {(101, 4)},
            })
        with patch.object(coverage, "lsof", return_value=handles), patch.object(coverage, "run", return_value="unknown"):
            self.assertIsNone(coverage.unix_sockets())

    def test_foreground_identity_and_unrecognised_shape(self):
        uid = os.getuid()
        records = (f'pid = 20 token=[sess=1 pid=20 uid:{uid},0,0 g:0,0 pV:5] type="Foreground"\n'
                   f'pid = 21 token=[sess=1 pid=21 uid:{uid+1},0,0 g:0,0 pV:6] type="Foreground"\n'
                   f'pid = 22 token=[sess=1 pid=22 uid:{uid},0,0 g:0,0 pV:7] type="UIElement"\n')
        with patch.object(coverage, "run", return_value=records):
            self.assertEqual(coverage.foreground_apps(), {(20, "5")})
        with patch.object(coverage, "run", return_value=records + 'pid = 23 type="Foreground"'):
            self.assertIsNone(coverage.foreground_apps())

    def test_stable_runtime_sample(self):
        lines = [
            "00:09 S ?? python3", "00:10 S ?? python3.15", "01:00 S ttys002 bash",
            "00:00:03 S ?? node", "00:11 Z ?? node", "05:00 S ?? unrelated", "01-00:00:00 S ?? node",
        ]
        data = "\n".join(f"{900000+i} 1 {os.getuid()} Wed Dec 9 10:11:12 2026 {row}"
                         for i, row in enumerate(lines))
        with patch.object(coverage, "run", return_value=data), patch.object(coverage, "kernel_path", return_value=""):
            self.assertEqual(coverage.runtime_processes(coverage.process_sample()), {900001: 1, 900006: 1})

    def processes(self, paths, parents=None):
        parents = parents or {}
        lines = [f"{pid} {parents.get(pid, 1)} {os.getuid()} Wed Dec 9 10:11:12 2026 01:00 S ttys002 tool"
                 for pid in paths]
        with patch.object(coverage, "run", return_value="\n".join(lines)), \
                patch.object(coverage, "kernel_path", side_effect=paths.__getitem__):
            return coverage.process_sample()

    def test_protected_simulator_group_requires_a_single_correct_owner(self):
        processes = self.processes({p: "/private/Sim" for p in range(101, 107)},
                                   {102: 101, 103: 102, 104: 101, 105: 104, 106: 999})
        processes = {p._replace(name="launchd_sim") if p.pid in (101, 104) else p for p in processes}
        self.assertEqual(coverage.simulator_processes(processes),
                         {101: 101, 102: 101, 103: 101, 104: 104, 105: 104})
        cli = [{"pid": 101, "section": "System & tools", "processes": [101, 102, 103],
                "sockets": [], "listeners": [], "blocked": "protected"},
               {"pid": 104, "section": "System & tools", "processes": [104, 105, 103],
                "sockets": [], "listeners": [], "blocked": None}]
        with patch.object(coverage, "run", return_value=json.dumps(cli)):
            data = coverage.snapshot("fixture")
        output = io.StringIO()
        with redirect_stdout(output):
            coverage.report_tools(data, processes, set())
        self.assertIn("Simulator PIDs 5/5", output.getvalue())
        self.assertIn("under protected launcher 2/5", output.getvalue())

    def test_tool_identities_and_family_names(self):
        paths = {101: "/private/tools/swift-frontend", 102: "/bin/postgres", 103: "/bin/bedrock_server",
                 104: "/bin/swift-frontend-old", 105: "/bin/java", 106: "", 107: "/bin/workerd"}
        before = self.processes(paths)
        self.assertEqual({p.pid: p.tool for p in before if p.tool},
                         {101: "build/test", 102: "database", 103: "game server", 107: "web server"})
        paths[101] = "/replaced/swift-frontend"
        stable = coverage.stable_set(before, self.processes(paths, {102: 3}))
        self.assertEqual({p.pid for p in stable}, {103, 104, 105, 106, 107})
        self.assertNotIn("/private/tools", repr(before))

    def test_foreground_bundle_requires_stable_unbroken_ancestry(self):
        app = "/private/Viewer.app/Contents/"
        paths = {101: app + "MacOS/Viewer", 102: app + "Helpers/helper",
                 103: app + "Helpers/Inner.app/Contents/MacOS/Renderer",
                 104: app + "MacOS/Viewer", 105: app + "Helpers/worker",
                 106: "/bin/sh", 107: app + "Helpers/after-shell",
                 108: "/other/Viewer.app/Contents/Helpers/helper", 109: app + "Helpers/detached"}
        parents = {102: 101, 103: 102, 104: 101, 105: 104, 106: 101, 107: 106, 108: 101}
        apps = {(101, "v1"), (104, "v2")}
        before = self.processes(paths, parents)
        self.assertEqual(coverage.bundle_descendants(before, apps), {102: 101, 103: 101, 105: 104})
        paths[102] = app + "Helpers/other-helper"
        stable = coverage.stable_set(before, self.processes(paths, parents))
        self.assertEqual(coverage.bundle_descendants(stable, apps), {105: 104})

    def test_missing_and_separately_reported_descendants(self):
        app = "/private/Editor.app/Contents/"
        paths = {101: app + "MacOS/Editor", 102: app + "Helpers/Render", 103: app + "Helpers/agent",
                 104: app + "Helpers/worker", 105: app + "Developer/swift-frontend", 106: ""}
        processes = self.processes(paths, {pid: 101 for pid in range(102, 106)})
        cli = [{"pid": 101, "section": "Apps", "processes": [101, 102, 104], "sockets": [], "listeners": []},
               {"pid": 103, "section": "Agents", "processes": [103, 104], "sockets": [], "listeners": []}]
        with patch.object(coverage, "run", return_value=json.dumps(cli)):
            data = coverage.snapshot("fixture")
        output = io.StringIO()
        with patch.object(coverage, "kernel_path", side_effect=paths.__getitem__), redirect_stdout(output):
            coverage.report_tools(data, processes, {(101, "1")})
        text = output.getvalue()
        self.assertIn("Named developer tool PIDs 0/1", text)
        self.assertIn("build/test 0/1", text)
        self.assertIn("Foreground bundle descendants 3/4", text)
        self.assertIn("2 under app · 1 elsewhere · 1 in multiple rows", text)
        self.assertIn("Missing descendant", text)
        self.assertIn("1 with no executable path", text)
        self.assertNotIn("/private/", text)

    def test_unavailable_paths_are_not_a_successful_sample(self):
        processes = self.processes({101: "", 102: ""})
        with patch.object(coverage, "run", return_value="[]"):
            data = coverage.snapshot("fixture")
        output = io.StringIO()
        with redirect_stdout(output):
            coverage.report_tools(data, processes, {(101, "1")})
        self.assertIn("samples unavailable", output.getvalue())
        self.assertNotIn("100.0%", output.getvalue())

    def test_cli_shape_and_private_report(self):
        cli = [{"pid": 11, "section": "Agents", "processes": [11, 12], "command": "private argument",
                "sockets": ["/tmp/private socket"], "listeners": [
                    {"pid": 12, "port": 3000, "transport": "tcp", "address": "private address"},
                    {"pid": 11, "port": 3000, "transport": "udp"},
                ]}]
        with patch.object(coverage, "run", return_value=json.dumps(cli)):
            data = coverage.snapshot("fixture")
        reference = coverage.Reference(
            {(12, 3000): {9}, (13, 3000): {9}}, {(11, 3000): {10}},
            {("listener", coverage.path_id("/tmp/private socket")): {(11, 5)}},
            {(22, "version")}, set(),
        )
        output = io.StringIO()
        with patch.object(coverage, "executable", return_value=("node", False)), redirect_stdout(output):
            coverage.report("1.2.3", data, reference)
        text = output.getvalue()
        self.assertIn("TCP PID/port 1/2", text)
        self.assertIn("UDP PID/port 1/1", text)
        self.assertIn("Unix listener paths 1/1", text)
        self.assertIn("shared socket counted under another PID", text)
        self.assertIn("Foreground app rows 0/1", text)
        self.assertNotIn("private", text)


if __name__ == "__main__":
    unittest.main()
