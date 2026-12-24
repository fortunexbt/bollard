# Bollard

A native Mac menu bar app for seeing what your tools and coding agents have running. Find the site an agent is building, trace a busy helper back to its session or review the jobs a project left behind.

**Zero dependencies.** Bollard is Swift and Apple’s own frameworks: no third-party packages, no Electron, no background helper and no telemetry SDK.

[![Bollard 4 showing sample projects and local servers](site/assets/share.jpg)](https://getbollard.pages.dev/)

[Download Bollard 4.3 for Mac](https://github.com/fortunexbt/bollard/releases/download/v4.3.0/Bollard-4.3.0.dmg) · [Try it in your browser](https://getbollard.pages.dev/#demo) · [Release notes](CHANGELOG.md)

## Install

On Apple silicon with macOS 26 or later, open the disk image and drag Bollard to Applications. Open Bollard and press **⌃⌥B**. Right-click the menu bar icon for settings. For the CLI on your path, install with Homebrew.

```sh
brew trust --cask fortunexbt/tap/bollard
brew install --cask fortunexbt/tap/bollard
```

Try `bollard --version`, `bollard --list` or `bollard --json`.

## Five views

| View | What you can do |
| --- | --- |
| Activity · ⌘1 | Find a server by exact port, inspect a process tree, bring an app forward or click a graph to switch between workloads and read-only process metrics. |
| Previews · ⌘2 | Open a local site in a separate WebKit window, switch to a 390-point viewport or jump to Safari. Follow new project screenshots, open links from agents or view a booted simulator. |
| Sessions · ⌘3 | See Codex families, Claude Code sessions, T3-linked jobs, previews and helper groups. Open a Codex thread in Codex, or a Claude Code session in the Claude desktop app. Unattributed helpers stay with their shared host. |
| Projects · ⌘4 | See jobs together by checkout or folder. Open the project or review eligible jobs together. |
| Review · ⌘5 | Inspect duplicate commands, orphaned jobs, activity after a turn finishes and sustained CPU, memory or thread growth. Auto Clean shows a proposed list before sending anything. |

Press **⌘L** and enter `:5173/gallery` to open a local route. Use **↑ ↓** to select, **⌘I** to inspect and **Esc** to go back. **⌘−** and **⌘+** make the whole panel smaller or larger, and **⌘0** restores it. The filter menu sits inside search. The **⋯** menu has the running version, settings, menu bar readouts and actions for the current view.

### See what an agent is seeing

Previews fills itself. Bollard finds local servers from their listening ports and reads recent Claude Code and Codex transcripts for what agents looked at. A server opens at the page an agent last visited, whether through a browser tool or a headless script. **From agents** shows the images an agent sent you, or linked in its reply, along with its newest screenshot. Earlier checks stay hidden. A screenshot that never became a file is copied from the transcript into a private cache for a day.

Bollard reads tool calls, the commands and code agents ran, and image links in their replies. It never reads other message text. Subagent work is skipped. Turn off **Agent Conversation Details** under Show in the ⋯ menu to skip this source. An agent can still pin a page or screenshot explicitly. With the MCP server it can call `share_preview`, or any agent can run:

```sh
preview="/Applications/Bollard.app/Contents/MacOS/Bollard"
"$preview" --preview "http://localhost:5173/settings" "Atlas · Settings"
"$preview" --preview "/absolute/path/to/mobile.png" "Atlas · Mobile"
```

An explicit share stores a local reference for up to 24 hours. Previews can also find recent images in project subfolders of `~/Pictures/Screenshots`. Links open on demand. WebKit uses an independent, nonpersistent store. A page you open may fetch its own resources. Bollard has no telemetry, privileged helper or remote dashboard. Its only request of its own is an hourly check of GitHub for a newer release. Each signed update installs while Bollard is idle. Turn off **Update Automatically** in the ⋯ menu to stop it.

### Stop with a known scope

- Stop asks the job to exit. If a process survives, Bollard shows the survivors and offers Force Quit. A second click confirms the action.
- Shared Codex services, recognized terminals and editors, and system processes are protected. A finished conversation is never permission to stop its host.
- Auto Clean requires an observed agent exit and a surviving, quiet, recognized helper without listeners. Attached, pinned, busy and uncertain work stays out. The process tree is checked again at confirmation.
- The CLI requires explicit root PIDs for eligible standalone agents and apps. MCP cannot end an agent session or quit an app.

## Development

```sh
swift build --jobs 2
.build/debug/BollardChecks --policy-only
.build/debug/Bollard --check-ui
swift format lint --strict -r Sources Tests Package.swift
```

The [reference](docs/reference.md) covers shortcuts, safety, local data, CLI, MCP, controllers and the longer live checks. See [coverage](docs/performance/coverage.md), [timings](docs/performance/README.md), [verification](VERIFICATION.md) and [changes](CHANGELOG.md).

### Separate local build

The preview runs alongside the installed release, with its own bundle identifier, preferences, history and global shortcut. Build on Apple silicon with Xcode and the macOS SDK. The deployment target is macOS 26, with additional native glass interaction on macOS 27.

```sh
./scripts/build.sh --preview
open "build/Bollard Preview.app"
```

Look for the bollard with the small **4**. Click it or press **⌃⌥⇧B**. Right-click it for settings. The build is locally signed by default. This command leaves the installed app, CLI and agent configuration in place.

If Bollard is useful to you, you can [support this project](https://fortunexbt.com/support).

[MIT licence](LICENSE)
