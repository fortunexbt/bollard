# Verification

Bollard 4.0, tested on 12 December 2026 on Apple silicon with macOS 27.2.1 and Xcode 27.2. Earlier results are in Git history.

## Reproduce the checks

```sh
swift build --jobs 2
swift format lint --strict -r Sources Tests Package.swift
.build/debug/BollardChecks --policy-only
.build/debug/Bollard --check-ui
.build/debug/BollardChecks
.build/debug/BollardChecks --auto-clean-only
python3 -B scripts/test_coverage.py -q
python3 -B scripts/coverage_lab.py .build/debug/Bollard
```

The live suite creates disposable servers, a launch agent and an application. It exercises signaling and removes the fixtures. The separate cleanup check needs over a minute to observe quiet time. See [the reference](docs/reference.md) for tool requirements.

- **Policy and binary** passed 19 policy cases, port lifecycle, CLI, MCP, local handoffs, privacy, session matching and control-scope checks.
- **Discovery** passed 12 comparisons against `lsof` over 194 listeners in one run. A fixture changed ports on an existing descriptor. The runtime lab passed 14 long-running cases. See [coverage and scope](docs/performance/coverage.md).
- **Native UI** exercised panel navigation, exact search, pins, aliases, history, conversations, gallery updates, a private WebKit store, three widths, window reuse, stale handoffs, Safari resolution and off-origin navigation refusal. An optional `--check-ui --check-booted-device` run captured one already-running Simulator device.
- **Cleanup** refused stale identities, kept unrelated siblings alive, reported a resistant process, checked the controller survivor and required a fresh tree. The closed-panel test stopped a quiet detached helper while sparing its reactivated sibling after 68 seconds in one run.
- **Installer** exercised a fresh install and an atomic replacement inside a disposable directory. This check left the existing installation and agent bridges running.
- **Website** passed six viewport sizes per engine in Chromium, WebKit and Firefox. To repeat with Playwright available, serve `site/` over HTTP and run `node scripts/test-site.cjs http://127.0.0.1:8080/ webkit` for each engine. Native captures on the site use fictional projects from the debug-only demo.

## Limits

These runs do not establish coverage on every Mac, every agent version or every workload. They do not measure other accounts or prove that a page is currently visible to an agent. The mobile browser tests use desktop engines at phone viewport sizes. The minimum deployment target is macOS 26. The recorded native runs were on macOS 27.
