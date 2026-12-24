# Bollard 4 reference

Bollard is a status item. The small **4** and **⌃⌥⇧B** identify the separate preview build. The regular bundle uses **⌃⌥B**. Right-click either 4.0 status item to open the settings menu directly.

## Finding a job

Activity groups your work into servers, background jobs, agents, agent commands, apps, simulators and system tools. Open a row to see its process tree, resources, listening endpoints, project, branch, launch context and available actions. Agent commands and system tools start collapsed. Expand them or search across them. Recent lists replayable servers that went away.

- A bare number matches an exact PID or port. `:3000` matches only that port in Activity. Ordinary words narrow results together.
- The menu inside the search field selects the sort order and launcher. An active launcher can be removed with one click.
- Pinning puts a job first and keeps it out of batch actions. The key includes its directory, executable and a fingerprint of its arguments. Earlier directory-wide pins are honoured until removed.
- Selecting a graph shows the largest jobs by CPU or memory, or the listening ports. Use **Processes** on a CPU or memory graph for a read-only list of your own processes and macOS services. These readings come from ps and use its CPU estimate and resident memory. They can differ from workload samples, which measure CPU between scans and sum physical footprints. The activity meter combines all cores. One fully used core counts as 100% in the process list. Select the same graph again to return.
- Projects groups jobs by checkout, then by working directory when a checkout is unavailable. Separate worktrees remain separate. Use the group menu for Finder, a directory copy or a review of eligible jobs.
- A port with an orange antenna is bound to all interfaces. Other settings, including a firewall, can still restrict access. Non-page ports copy their number instead of opening a browser.

| Key | Action |
| --- | --- |
| ⌘1 through ⌘5 | The tabs, in the order you dragged them into: Activity, Previews, Sessions, Projects, Review by default |
| ⌘− ⌘+ ⌘0 | Zoom the whole panel from 75% to 150%, or back to actual size. Bollard remembers the size and fits it to smaller screens |
| ⌘F | Focus search |
| ⌘L | Go to Previews and enter a local address such as `:5173/gallery` |
| ↑ ↓ | Move through results |
| Return | Open the selected or first site, gallery, conversation or job |
| ⌘I | Inspect the selected row or go back |
| ⌘O | Open a server, open the selected preview in Safari or jump to the focused conversation |
| ⌘P | Pin or unpin the selected job |
| ⌘R | Request a fresh scan |
| ⌘⌫ | Arm Stop for the selection, press again to confirm |
| ⌘⇧⌫ | Arm Force Quit for the selection, press again to confirm |
| Esc | Cancel the pending action, go back, clear the filter or close the panel |
| ⌘W | Close a preview window |

### When the Mac feels slow

A high thread count alone can be normal. Open a row to compare its total OS threads with the ones the kernel reports as runnable. A plus sign means some processes could not be measured. Activity points to the group with the most runnable threads when at least twice the logical core count and at least 16 are runnable in one sample. Review also lists these groups. These counts change during the scan. Use the CPU graph and the one-minute load average for context. A load average is a count, not a percent.

Bollard groups each active Simulator runtime under its own launcher. Its apps and services are read-only. When two runtime processes identify the same booted device, or the launcher identifies it, the group can show its device name. The **Simulators** section in Previews can take a frame from that specific device on request. Bollard decodes the frame and removes the private temporary file before showing it. Refresh with **⌘R**. Bollard never boots a device, sends input to it or shuts it down.

## Seeing an agent’s work

**Previews** brings five sources together. None of them needs a prompt or setup.

1. Local site candidates come from a server’s listening TCP sockets and program metadata. Control and inspector ports are filtered where recognized. Bollard can associate recent loopback connections with Safari, WebKit and Chromium-family clients. A browser label lasts up to two minutes for the same workload. It describes a connection, not a confirmed page. The scanner makes no HTTP requests.
2. Agent transcripts show what Claude Code and Codex opened. Bollard reads the 12 most recently changed main-session transcripts of each agent from the past day: `~/.claude/projects` for Claude Code and the newest day folders of `~/.codex/sessions` for Codex. It starts with the last 8 MiB of each and then reads only appended lines. Claude Code subagent transcripts and Codex sessions marked as subagents are skipped. Bollard decodes assistant tool calls, the shell commands and code cells agents ran, and markdown image links in their replies. It looks only for loopback URLs passed to browser navigation and `goto` calls, and for absolute PNG, JPEG or WebP paths from screenshot tools, `screenshot({ path })`, `view_image`, file reads and `SendUserFile`. Other message text is never parsed.
   A local site opens at the newest page an agent visited on it, but only if the listening process started before the visit. A later process on the same port starts clean. **From agents** lists the images an agent sent or linked, then its newest screenshot that still exists. Earlier screenshots from the same session count as hidden checks. A screenshot an agent received only inline, such as a browser tool result, is decoded from its transcript line when it is the one shown. It is copied to `~/Library/Application Support/Bollard/AgentShots/`, private to your account, and removed after a day. Desktop captures from computer-use tools are excluded. Each file is checked again before Bollard shows or opens it. Turn off **Agent Conversation Details** under Show in the ⋯ menu to skip this source.
3. An explicit `--preview` or MCP `share_preview` handoff preserves the route or a path to an image. The shelf holds up to 24 local references for 24 hours in `~/Library/Application Support/Bollard/Previews/`. Expired references disappear from the list and are pruned on the next read or update. The regular and preview builds share this shelf. Removing an entry leaves the file and process alone. Supply HTTP(S) loopback URLs or absolute paths to local PNG, JPEG or WebP images. Omit private parameters and sensitive titles. The app rejects recognizable authorization parameters and credentials, but cannot recognize every secret.
4. Recent screenshots come from project folders and one level of nested run directories (up to eight per project) in `~/Pictures/Screenshots`. Discovery is bounded and limited to recent local files owned by your account. It skips loose files, hidden items, symlinks and cloud placeholders. It shows up to 12 images per project from up to 12 projects in the past day. Images are checked again before decoding. Turn this off with **Recent Project Screenshots** under Show in the ⋯ menu. The gallery follows new files and replacements while its window has focus. Step back to pause, or use **Follow Latest** (⌘L) to catch up.
5. A booted Apple Simulator with a verified device ID offers an on-demand frame. This requires the active Xcode toolchain and a simulator display that supports screenshots.

Click a site or press Return for WebKit. Each window uses nonpersistent browser data, with back, forward, reload, three viewport widths (⌘1, ⌘2, ⌘3 for Fit, 768 pt and 390 pt) and a Safari handoff (⌘O). Press ⌘L to edit the route, ⌘D to save it and ⇧⌘C to copy it. A saved site is tied to its listener when resolved. If another job takes the port, share a fresh link. Top-level navigation is confined to the original scheme, host and port. Subresources and embedded content can make requests. A narrow window tests viewport width, not iOS device emulation. The Safari button uses your installed Safari. Safari Technology Preview appears in the row menu when installed. Neither route attaches to an agent’s browser or copies its cookies. If a preview is stale, check the server or ask the agent to share a fresh screenshot.

**Sessions** lists available Codex conversation families and local agent processes. The Codex desktop and its shared services are inspect-only. A verified writer descriptor establishes the host association. Indexed read-only lookups use local titles, family links, working directories and the latest reported turn state. They do not read conversation bodies. Missing metadata stays unknown. The local schema can change between Codex releases. Turn off **Agent Conversation Details** under Show in the ⋯ menu to skip this discovery. The open action uses the [Codex thread link](https://learn.chatgpt.com/docs/app/commands).

A helper group is one direct child and its descendants. Attribution requires an unambiguous thread ID. A directory match alone is insufficient. Shared helpers stay under the host. A Claude Code session record is accepted only when the PID and start time agree. A completed turn, a failed turn and an archive flag describe conversation state. None establishes that an operating-system process has exited.

A Claude Code session that the Claude desktop app also shows gets **Open in Claude** in its inspector and ⋯ menu. Bollard reads `local_*.json` records in `~/Library/Application Support/Claude/claude-code-sessions/` for the desktop session ID, title and archive flag, and matches the CLI session ID or the last assistant session ID after a resume. Records over 4 MiB, archived sessions and IDs that are not `local_` plus up to 64 letters, digits or hyphens are skipped. A record is decoded again only when its file changes. The button opens `claude://code/continue?session=<id>`.

A completed conversation stays visible when a site is still live or a linked helper has sustained activity. A newly failed turn moves up until inspected. Bollard only flags a failure this way after observing a running turn on the same host or, if a host is unavailable, the same surviving tagged job. A search or status filter preserves the parent as context and focuses the matching thread. Use **Copy Codex Link** to return to the focused conversation later.

### T3 Code

T3 Code marks its [agent commands](https://github.com/pingdotgg/t3code/blob/f9d13c18876182b75f222fa2b672eeb7ce415a7e/apps/server/src/preview/PortScanner.ts#L82-L86) and [terminal jobs](https://github.com/pingdotgg/t3code/blob/f9d13c18876182b75f222fa2b672eeb7ce415a7e/apps/server/src/terminal/Manager.ts#L1957-L1977) with a thread ID. Bollard recognizes the marker even after a shell exits. A single ID must agree across the job. A mixed process tree or shared host is never assigned to one T3 thread.

When conversation details are enabled, Bollard looks up only marked jobs in the local T3 v2 thread and latest-run indexes. It uses title, provider, branch, archive and settlement state, run status, and the local environment ID to form a [T3 desktop link](https://github.com/pingdotgg/t3code/blob/f9d13c18876182b75f222fa2b672eeb7ce415a7e/packages/shared/src/promptLinks.ts#L234-L267). The T3 and Codex IDs stay separate. If the schema, index or environment cannot be verified, the corresponding details or link stay unavailable. No transcript search, T3 service connection or remote environment support is required. An explicit marker is a display hint and never grants permission to stop anything.

## Review and cleanup

Review surfaces likely leftovers, duplicate commands, sustained activity and protected hosts with many low-CPU helpers. A warning can indicate a legitimate build. Inspect the linked job before deciding. The warning thresholds are at least 50% of a CPU core for 30 seconds or growth of at least 32 threads over at least three increases in two minutes, reaching 64 threads or more. Memory growth requires at least three increases of 16 MiB or more within two minutes, totaling at least 512 MiB and 25% of the baseline. Gaps over 90 seconds reset the activity evidence.

Auto Clean builds a proposal. It requires a recognized helper observed as a direct child of an agent, an observed owner exit, reparenting to PID 1, at least one minute detached, and sustained CPU below 0.5% for every member. Runnable threads, rising thread counts and memory steps of at least 16 MiB also interrupt the quiet period. There must be no listeners, attached terminal, T3 terminal marker, foreground member, protected or pinned descendant, active controller, launch service or thread-growth warning. Restarting Bollard discards that evidence. Jobs already detached when Bollard starts need manual inspection.

Manual batch review accepts eligible unmanaged servers and background jobs. The review shows the proposed roots and total process count. Confirmation rechecks pins, process identities, ownership, arguments, membership, listeners and launch labels. For a surviving agent helper, it also checks recent CPU time just before signalling. Stale samples, siblings that woke up and changed trees are refused. Batch progress reports the actual outcome. Estimated memory is never a guarantee of how much RAM will be released.

### Per-job controls

- Stop sends SIGTERM and normally waits four seconds. Interrupt uses SIGINT. Force Quit sends SIGKILL and waits 1.5 seconds. Unsaved work may be lost. Apps in the menu use native quit requests.
- A normal single-job stop follows the current tree under its verified root. Protected branches and their descendants stay out. A reviewed batch requires the exact reviewed tree. Each process signal uses `proc_signal_with_audittoken` and rechecks the process generation. A suspended process may first be resumed.
- Eligible standalone agents require deliberate inspection. Servers they launched as separate jobs remain separate. A helper PID or port cannot select its host. The app, execution service and shared app server for Codex are protected.
- Restart stops the job, then opens the original command and directory in a new Terminal window. It does not preserve the source shell’s environment. Inline source, recognizable sensitive flags, oversized arguments and unavailable commands are excluded from replay. Recent stores up to 15 replayable entries in local history. Forget removes an entry.
- Unloading a service checks the user’s active launchd label first. Ordinary agents use `launchctl bootout`. Homebrew services use `brew services stop`. Stopping a process without unloading its service can let launchd restart it.

## Command line

```sh
bollard
bollard --version
bollard --list [query]
bollard --json [query]
bollard :3000
bollard --preview <url-or-absolute-image-path> [title]
bollard --stop <target>
bollard --interrupt <target>
bollard --kill <target>
bollard --free-port [start]
bollard --wait-port <port> [seconds]
bollard --wait-free <port> [seconds]
bollard --mcp
bollard --login-status
```

Use `:3000` or `port:3000` to target the verified listener and `pid:1234` to target a workload root. Exact project names and bare numbers must be unambiguous. Standalone agents and apps require an explicit root PID. Exit codes are 0 for success, 1 for usage or other errors, 2 for refusal, survivors or timeout and 3 for a stop, interrupt or kill with no match or for no available port. An empty listing succeeds. Free-port discovery starts at 3000 by default. Waits default to 30 seconds.

`--json` returns rows with `name`, `runs`, `kind`, `section`, `pid`, `processes`, `ports`, `listeners`, `sockets`, `provenance`, `origin`, `branch`, `directory`, `command`, `cautions`, `blocked`, `launchd`, `exposed`, `orphan`, `url`, `memory` (resident bytes), `footprint`, `threads`, `runnableThreads`, `threadsMeasuredProcesses`, `threadsComplete`, `cpu` and `uptime`. `cpu` is the average since each process started, because a single scan has no earlier sample. The MCP server measures from its previous scan when it has one. Private or opaque commands can be empty. Treat the output as local diagnostic data.

## MCP server

`bollard --mcp` speaks JSON-RPC over stdio. The seven tools are `start_server`, `list_servers`, `port_owner`, `free_port`, `wait_for_port`, `share_preview` and `stop_server`. MCP will not quit apps or end agent sessions. The wait timeout is capped at 120 seconds. Port checks can contact loopback when requested.

`start_server` runs a shell command in a folder you name, passes a free port as `PORT`, and waits until the command listens. It then requests `/`, or the `path` you give, and returns a URL that works, with `https` where the server uses it, and the HTTP status. If the command exits, it returns the end of its log. When a tool ignores `PORT`, Bollard finds the port it really chose and doesn't settle for a debugger or helper port that opened first. Two sessions that ask for one port get different ones.

Set `replace` to restart. It stops the server this session has on that port, or its earlier run of the same command, and starts again on the same port. It never stops anyone else's.

A server and everything it started stop when the agent session closes, however it closes, and any that ignore the request are force quit three seconds later. That includes servers that put themselves in the background, which Bollard follows by a `BOLLARD_SERVER` variable in their environment. Apps a command opens stay open. Pass `keep_running` to leave a server up. If the MCP process itself is force quit, its servers survive and appear in the panel like any other job.

Each server logs to a private file in the temporary folder. A log over 8 MB is cut to its last lines while the session runs, and it is deleted when the server stops or the session ends.

`stop_server` takes `:port`, `pid:` or a project name. For a server this session started, any port or PID that Bollard returned stops the whole job. Another session can stop it by port or PID too, without touching the session that started it.

`list_servers` and `port_owner` answer in one line per job instead of JSON. `list_servers` shows servers only until you pass a query. Set `details` for the full JSON of up to 10 matches. `port_owner` leaves out the command when it, or the shell that ran it, could hold a secret. The server also sends agents short instructions on when to use each tool.

Use the full path to the executable you intend to run. The **⋯** menu can copy a Claude Code setup command. The new tools require a 4.0 server. Launching the preview leaves existing MCP processes and settings unchanged. **Copy for Agent** provides a short summary without the raw command.

## Controller scripts

For services with their own shutdown routine, declare the controller in `~/Library/Application Support/Bollard/controllers.json`.

```json
{"controllers": [{"directory": "~/servers/world", "script": "control.py", "sha256": "…", "label": "Saves and backs up", "timeout": 60}]}
```

The Python executable, script, `run` argument, directory and script fingerprint must match. A regular Stop signals the controller and waits for it and its children to exit. If the script changes, review its contents before updating the fingerprint.

## Sampling and scope

The process table and same-user descriptors are local system calls. A listening TCP socket, bound unconnected UDP socket or named Unix listener can be visible even when the owner cannot be stopped. Ownership is deduplicated across inherited descriptors. Other users, unreadable processes, scratch Unix paths, short-lived one-shots and private browser state are outside complete coverage. See [the comparison method](performance/coverage.md).

The panel normally scans every two seconds while open and every 30 seconds while closed, slowing to five seconds after the first ten, ten seconds once untouched for a minute, and 120 seconds while closed on a quiet Mac. Closed scans retain activity evidence for agents and surviving helpers. The menu bar can show server count, agent sessions, whole-Mac CPU, memory and network rates. System graphs sample every two seconds when needed. Whole-Mac CPU is a share of all cores. A process using one core shows 100%. Memory pressure is reported separately from installed memory, compression and swap. Interface rates exclude loopback and tunnels.

## Updates

Bollard keeps itself current without an update framework. When it opens and then hourly, it asks GitHub’s API for the repository’s latest release. That request carries no identifier beyond the app version. A final release newer than the running copy, with `Bollard-<version>.dmg` attached to that release, is downloaded and mounted read-only. Bollard copies the app out beside the running one. The copy must meet the running app’s designated code requirement, with the same identifier from the same Developer ID team, and must report the promised version. Anything else is discarded. The verified copy replaces the app in one rename while the panel and preview windows are closed and nothing is stopping. Bollard then reopens. If something is open, the update waits for the next hourly check, **Restart to Update** in the ⋯ menu, or Quit.

Turn off **Update Automatically** in the ⋯ menu to stop the hourly request. **Check for Updates…** still asks on demand. Preview and locally built copies are ad hoc signed and never update. If Bollard can’t write to its folder, the check reports that, and you can update with Homebrew or the disk image.

## Build and verification

```sh
swift build --jobs 2
.build/debug/BollardChecks --policy-only
.build/debug/BollardChecks
.build/debug/BollardChecks --auto-clean-only
.build/debug/Bollard --check-ui
.build/debug/Bollard --show --scrolltest
swift format lint --strict -r Sources Tests Package.swift
python3 -B scripts/test_coverage.py -v
swift build -c release --jobs 2
.build/release/BollardBench
./scripts/build.sh --preview
```

Run the live checks on a logged-in Mac with Node at `/opt/homebrew/bin/node`, Python 3 and Xcode. They use dedicated fixtures, including a user launch agent and disposable servers. Auto Clean takes over a minute by design. The scrolling diagnostic measures main-thread timer delays, not display refresh frames.

`./scripts/build.sh` creates the regular bundle, `./scripts/install.sh` replaces its installed copy and links the CLI, and `./scripts/dmg.sh` builds a release image. Signing and notarization for distribution require a Developer ID signing identity and a notarytool profile. Local preview builds are separate. See [verification](../VERIFICATION.md) and [performance](performance/README.md).
