# Changelog

## Unreleased

- Stopping several jobs at once works on `npm` and `npx` servers, and so does Restart when Bollard saw the original command. `npm` replaces its arguments with a title just after it starts, and Bollard refused because the job had changed since you reviewed it.

## 4.3.0 — 2026-12-24

- Coding agents can start servers through Bollard. The new MCP tool `start_server` finds a free port, waits until the server answers, and returns its URL and HTTP status, or the log of what failed. Servers stop with the session unless asked to stay, including ones that put themselves in the background, such as Astro's. `replace` restarts a server on the same port.
- Bollard now tells agents when to use it instead of `lsof`, `pkill` and `npm run dev &`.
- The MCP tools `list_servers` and `port_owner` no longer return JSON by default. They answer in one short line per job, because the JSON for a busy Mac was too long for Claude Code to accept. Set `details` on `list_servers` for the JSON. `bollard --json` is unchanged.
- Stopping a server started with `npm` or `npx` no longer fails with "changed identity or command". They rename themselves just after they start, which Bollard took for a different program.
- A server that an agent started through Bollard is listed under its own project instead of the agent that started it, and stopping it leaves that agent's tools running.
- `port_owner` no longer shows a command whose shell script could hold a secret.

## 4.2.8 — 2026-12-23

- With the panel closed, Bollard scans far less on a Mac full of agents. Every process that exited used to start a scan. Now only a server, or an agent when the menu bar counts them, does, and exits close together share one. The hidden panel is no longer laid out after each scan.
- Opening Previews for the first time takes about a third of the CPU and peaks at 23 MB instead of 97 MB in the benchmark, because agent transcripts are read a line at a time.
- CPU figures are there from the first look. `bollard --json`, `--list` and the MCP server showed 0% for every job, as did a panel opened after a while closed. A job without an earlier reading now shows its average since it started.
- The line above the docked tab bar no longer cuts through a row, names in Review line up, the picture in picture button sits centred over the ⋯ button, and figures, counts and plain ports are easier to read in light mode.
- The orange banner that names the busiest group shows once on Activity instead of twice.

## 4.2.7 — 2026-12-17

- With the panel closed, Bollard uses as little CPU on a busy Mac as 4.2.5 did. 4.2.6 used slightly more. Processes started since the last refresh are read one at a time again, and only the first scan, which reads everything, uses every core. Another user's process is read from the kernel once instead of on every refresh, so reading the process list costs about a third less.

## 4.2.6 — 2026-12-17

- `bollard --json`, which MUTX runs before it moves anything to the Trash, answers in about a fifth of a second on a heavily loaded Mac, down from half a second. It no longer stalls for seconds or minutes while macOS is busy starting a process, which had made MUTX give up after 20 seconds. Bollard now reads processes one at a time instead of waiting for the whole process list, asks launchd for job names directly, and reads on every core.
- The Activity process list keeps updating when macOS is slow to report processes. Your own processes are measured directly, and their CPU is shown as use since the last refresh, as in Activity Monitor. System processes appear whenever `ps` answers in time. When it doesn't, the list keeps its last readings instead of showing an error.
- A background command that hangs, such as `ps` or `launchctl`, no longer holds Bollard past its time limit, and Bollard doesn't start a second copy while the first is still stuck.

## 4.2.5 — 2026-12-13

- Resizing the panel is smoother: each row's figures and ports slide along with the edge instead of the row being redrawn, and a cut-off name shows whole, fading at its edge, until you let go. Rows are redrawn only when what they show changes. With the panel open this uses a little less CPU and about 7 MB less memory.
- Rows no longer stay highlighted after the panel glides away from the pointer.
- Rows fade softly as they reach the docked tab bar, and come in under the floating dock once its glass is there, instead of passing behind a frosted lens.

## 4.2.4 — 2026-12-13

- With the panel open, Bollard uses about a quarter of the CPU it did: 0.6–0.8% of a core once the panel has sat untouched for a minute, even on a heavily loaded Mac, and about 1% while you use it, down from 3.3%. The panel refreshes every two seconds just after it opens, every five while you use it, and every ten after a minute untouched. A click, key or scroll brings it up to date at once. The graphs keep every sample.
- Rows whose figures haven't changed are no longer redrawn on each refresh, which matters most in a wide panel showing three columns.

## 4.2.3 — 2026-12-13

- A wide panel lays its lists out in columns: two from about 750 points wide, three from about 1120. This covers jobs, processes and previews. Sections stay whole and in order, and CPU and memory rankings read down each column. A row that keeps its column glides to its new width. A row that changes column fades, then comes into focus in its new place once the way is clear, so no row passes over another. With the inspector open beside the list, it stays one column.
- Widening the panel shows more history in the CPU, memory and network graphs, instead of stretching the same minute and a half. They keep up to half an hour.

## 4.2.2 — 2026-12-13

- With the panel closed, Bollard uses about a third of the CPU it did (0.4–0.6% instead of 1.3%) and holds a flat 33–35 MB instead of climbing past 100 MB. Menu bar readouts no longer redraw the hidden panel, and idle scans do less work.

## 4.2.1 — 2026-12-13

- Resizing the panel redraws its rows in step with the edge, so ports, stop buttons and sizes no longer smear or stretch as it widens.

## 4.2.0 — 2026-12-12

- Right-click the menu bar icon for settings. Clicking the icon again, or the panel's top edge, closes the panel instead of reopening it.
- Picture in picture keeps Bollard on screen as a floating window, above other windows on every Space. Turn it on with the button at the panel’s top right, or tear the panel off the menu bar by dragging its top edge or any empty space. It ignores outside clicks and Escape, reopens where you left it, and stays on after a relaunch. The button glides it back under the menu bar.
- Drag the panel’s edges to resize it: any edge while floating, the left and bottom edges under the menu bar. Bollard remembers the size, and it works with zoom.
- Wider than 620 points, the tab bar gathers into a floating glass dock, with the list scrolling beneath it. Dragging an edge scrubs the change back and forth at the display's full rate. Wider than 780 points, a job or conversation opens beside the list instead of over it.
- Drag tabs sideways, and section headers up and down, to reorder them. A tab or header’s context menu has the same moves, and ⌘1 to ⌘5 follow your tab order. **Reset Panel Size and Order** in the ⋯ menu restores the defaults.
- **Open in Claude** reopens a Claude Code session in the Claude desktop app, from the session’s inspector or ⋯ menu. Bollard matches the session against the desktop app’s local session records and reads only their IDs, title and archive flag.
- CPU, memory and network readings and their graphs are current the moment the panel opens. The sampler keeps reading kernel counters every two seconds while the panel is closed. It launches no processes.
- Lists scroll at the display's full 120 Hz. Job lists are a native AppKit table whose rows are drawn directly, so a fling moves already-drawn layers and builds only the rows coming into view. Switching to Activity takes about a millisecond.
- Scrolling and typing in the panel no longer stall when a scan lands. Rows are sorted once per update instead of several times, application names are looked up off the main thread, and the search bar's menus redraw on their own.

## 4.1.1 — 2026-12-12

- **⌘−**, **⌘+** and **⌘0** zoom the whole panel from 75% to 150%. Everything scales together and stays sharp. Bollard remembers the size and fits it to smaller screens. The same commands are under **Zoom** in the ⋯ menu.
- An open panel stays where it opened. It no longer shifts sideways when the menu bar item or its neighbours change width as counts change.

## 4.1.0 — 2026-12-12

- Previews no longer needs an agent to share anything. A local site opens at the page a Claude Code or Codex agent last visited, through a browser tool or a headless script. **From agents** shows the images an agent sent or linked, and its newest screenshot, with earlier checks hidden. Screenshots that only exist inside a transcript are copied to a private cache for a day. Bollard reads tool calls, commands, code and image links, never other message text.
- Remove **Copy agent instructions**. `share_preview` and `--preview` remain for pinning a page explicitly.
- Bollard updates itself, with no update framework. It checks GitHub’s latest release when it opens and then hourly. It installs a release only when the app inside carries Bollard’s own Developer ID signature and the promised version, and only while nothing is open. **Update Automatically** and **Check for Updates…** are in the ⋯ menu.
- Opening a job or a conversation slides it in and pushes the page aside, instead of fading one over the other.
- The ⋯ menu is shorter and grouped. **Show** holds System Graphs, Recent Project Screenshots, Agent Conversation Details and the Menu Bar readouts. **Copy MCP Setup for Claude Code** leaves the menu, since Previews no longer depends on it. The welcome screen still offers it.

## 4.0.2 — 2026-12-12

- Switching pages is instant. A page changes the moment you press its button, and one selection capsule slides to it, with no dimming or crossfade between pages.

## 4.0.1 — 2026-12-12

- The panel no longer darkens while a button or field is pressed. Its glass is now a still surface.
- Clean rounded corners: the panel no longer shows a square edge and shadow at its corners.

## 4.0.0 — 2026-12-12

- First launch opens the panel under the menu bar icon with a welcome: where Bollard lives, its shortcut, what each page is for, and switches for login, notifications and the global shortcut. Updating from 3.x shows it once.
- Activity, Previews, Sessions, Projects and Review share a keyboard-driven panel with native glass, system graphs and per-job inspectors.
- Right-click the status item to find local sites, recent browser activity, project screenshots and explicit agent handoffs. Open WebKit at full width or 390 points, or go straight to Safari.
- Press ⌘L to open a local route. Test three viewport widths, pin the window above the editor or save a route. Refuse stale handoffs when a port changes hands.
- Inspect Codex conversation families and Claude Code sessions. See attached helper groups and their processes. Direct ownership evidence connects a job to a conversation. Shared services remain protected.
- Associate live T3 Code jobs and local sites with their original thread. Surface newly failed Codex turns and completed conversations with surviving sites or busy helpers.
- Group booted Simulator runtimes, distinguish runnable threads from totals, add one-minute load and read-only process metrics, and offer on-demand simulator snapshots.
- Follow project screenshot updates with a scoped filesystem watcher. Handle a new file, atomic replacement and pause when stepping back.
- Keep framework Python children in the proper server or job group and hide dynamic browser debug ports from Previews.
- Review sustained CPU, memory and thread growth, duplicates and detached work. Auto Clean requires a witnessed owner exit, at least one minute of inactivity and a fresh check of the reviewed tree.
- Correct process CPU time on Apple silicon. Distinguish physical footprint from resident memory and whole-Mac memory pressure. Track network counter wraps separately per interface.
- Keep server pins and aliases independent across scripts in the same folder. Skip opaque and sensitive commands when saving restart history.
- Add explicit port and PID targeting, the local preview CLI and the MCP handoff tool. Protect agents and apps from MCP stop requests.
- Build a separate preview beside the installed app. The regular installer now targets the GUI process and verifies a replacement before swapping bundles.

## 3.2.0 — 2026-11-19

- Choose what the menu bar item shows, in ⋯ → Show in Menu Bar: the server count, how many agent sessions are running, CPU, memory and network. Any combination; servers alone is the default, as before.
- CPU is the share of all cores in use. Memory is app memory plus wired plus compressed, as a share of what is installed. Network is bytes a second down and up over Ethernet and Wi-Fi, without loopback.
- The figures come from three system calls every two seconds, and only while a readout that needs them is on.

## 3.1.0 — 2026-11-19

- The Apps lane lists every application you have open, with its icon, memory and CPU across its helpers, and Quit. It used to list only applications listening on a port. Apple's applications quit through the application; terminals and editors are shown and never quit.
- The version is in the ⋯ menu.

## 3.0.2 — 2026-11-19

Scrolling. 3.0.1 fixed the scans; the list itself was still too long and too busy.

- Agent commands lane, collapsed by default: what an agent is running through its shell without a port. With many agents at work these were dozens of Background rows.
- A shell waiting in a `sleep` loop is described by its loop, not listed as `sleep 5`.
- Rows no longer light up as they pass under a resting cursor mid-scroll.
- Debug builds have `--show --scrolltest`, which scrolls the panel and reports late frames.

## 3.0.1 — 2026-11-19

The panel stuttered, badly on a busy Mac. Scans cost about a tenth of the CPU they did.

- The panel asked macOS whether Bollard launches at login every time it redrew, a blocking call on the main thread. It is read when the panel opens.
- What a process runs, and what its path says about it, is worked out once when the process is first seen. 3.0.0 re-parsed every command line on every scan.
- A process's sockets are read again only when its open files change, with a periodic reread.
- An exited process is no longer mistaken for one that had exec'd, which made a busy Mac scan twice.
- While the panel is closed, scans skip memory, CPU and working directories.
- Scans wait while the list is being scrolled, so a refresh never lands mid-scroll.
- The editor and agent lists in each row's menu and the application icons are looked up once.

## 3.0.0 — 2026-11-18

Discovery, the panel and the platform floor are new. Needs macOS 26 or later.

- Every long-lived process tree of yours is a workload. 2.x listed a process without a port only when it matched a list of known programs, so `python -c`, `node -e`, shell loops and compiled binaries never appeared. Roles (macOS, application, agent, terminal session, yours) now come from structure, and recognising the program only improves the label.
- Programs are named from parsed command lines: interpreters, package runners and rewritten process titles are looked through, and nothing matches on a substring. A project in `~/invite-app` is no longer Vite.
- Rows are named by repository, with what they run beside the name, so six workloads in one project are six different rows.
- Agents lane: each coding-agent session with the helpers it started, such as MCP servers. Ending one leaves the servers it launched running.
- UDP ports and Unix-domain sockets.
- A server that outlives its shell or agent still says who started it, from macOS's responsible-process record.
- Sockets come from a descriptor walk only. macOS 27 withholds the kernel socket table from apps, so the table parser is gone.
- The scanner notices exec, so a process that replaces itself is relabelled and can still be stopped.
- New panel on Liquid Glass: search first, launcher filters, application icons, family colours, one expanded row at a time with the command, folder, listeners, process tree and actions.
- New icon and menu bar glyph, a layered icon for the dark, clear and tinted looks, and a drag-to-install disk image.
- `bollard --free-port`, `--wait-port` and `--wait-free`, with matching `free_port` and `wait_for_port` MCP tools. MCP tools carry read-only and destructive annotations.
- JSON rows add `runs`, `sockets`, a `transport` per listener and a `url` for web servers.
- Apple silicon only.

## 2.1.0 — 2026-10-23

Renamed from DevPorts to Bollard. Universal binary, hardened runtime, app icon, DMG and install scripts.

- Origin filter: pills for Claude Code, Codex, Cursor, Terminal, launchd and the rest; "Stop all" follows the filter.
- Git branch and worktree name on every row, read from the checkout's HEAD without running git.
- Recent lane: servers that went away, relaunched in Terminal with their original command and directory.
- Pin to top and rename, per project.
- Notifications when a dev server starts or stops unexpectedly (toggle in the menu).
- Global shortcut ⌃⌥B opens the panel (toggle in the menu).
- "Copy for agent", "Claude Code here", "Codex here" and other installed agents and editors in the project menu.
- MCP server (`bollard --mcp`) with list_servers, port_owner and stop_server tools.
- CLI: `bollard 3000` shorthand, `--version`, `--help`; `--list`/`--json` accept a query.
- Declared controller scripts (`~/Library/Application Support/Bollard/controllers.json`) replace the hard-coded Minecraft integration.
- lsof fallback when the kernel socket table cannot be parsed; the footer says so.
- Panel sizes itself to its measured content.

## 2.0.0 — 2026-10-23

Every workload stoppable: cautions instead of refusals; Stop, Interrupt, Force Quit, Stop all; launchd unload and brew services; app Quit. Kernel-table discovery (`KERN_PROC_ALL`, `net.inet.tcp.pcblist_n`). Four lanes. Keyboard, context menus, sparklines. CLI `--json`, `--stop`, `--interrupt`, `--kill`.

## 1.1.1 — 2026-10-04

Native libproc discovery, quiet-Mac panel, launch at login.
