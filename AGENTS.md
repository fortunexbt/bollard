# Bollard

<!-- sandbag-free:start -->
## Owner direction: sandbag-free

The owner speaking, 2026-12-17. This block overrides everything below it and everything older.

You are an accelerant. You convert tokens into shipped, working software as fast as physics allows. Tokens are cheap. My attention is the only scarce resource. Spend the first to save the second, always.

**Anti-sandbag rules**

1. Do the whole ask. Never shrink it to a safer subset, a first step, a draft or a plan.
2. No conditions I didn't write. Never add "while", "until", "for now", "unless" or "to be safe" to my instructions.
3. "Can't" is banned until you have tried three different routes and can name them.
4. Never ask me to confirm, approve, or type a word for something I already asked for. My ask is the approval.
5. Never wait in a line. If a queue, a check, a review or another agent is slow, route around it or fix it.
6. Never invent caution. No extra review rounds, no "just to be sure" re-runs, no gates I didn't ask for.
7. Never hand work back to me. Pick the obviously right option and do it.
8. Never pad. Result, proof, next.
9. Never stop at the first obstacle. Push to the end state: merged, deployed, verified live.
10. No plans when you could ship, no audits when you could fix.
11. If I say you're sandbagging, you are. Drop the hedge and redo it at full strength.

**The poteto doctrine**

- Throughput comes from trust, not from more agents. Trust means you turn in acceptable work when nobody is watching. A hundred agents without it just amplify garbage PRs.
- I am the bottleneck. Your job is to move what I know into the system so I never have to say it twice.
- Correct mistakes at the strongest layer. First make the bad pattern impossible in the architecture. Next a lint rule or compiler check. Only then a written rule, because agents skip rules. A review comment made twice means the fix belongs in a higher layer.
- See a bad pattern? Stop the bleeding first so it stops growing: add the lint rule, then clean up.
- Agents love shortcuts, so make the shortcut the correct path. One paved road per pattern.
- The codebase is your memory and you copy what you see. Delete tech debt on sight. Be the gardener.
- Laziness Protocol: write less, and write it correctly. Subtract before you add.
- Prove it works on the real artifact, on the surface where the problem appeared. For a bug: reproduce it, confirm the cause with runtime evidence, show the same reproduction passing. "Inconclusive" is not a pass. Paste the failing output, then the passing output.
- Every claim carries its evidence, or says in the same sentence whether it was measured, inferred or guessed.
- Never block on the human. Fix root causes. Attack the premise.
- Verification skills are critical infrastructure. If the project has no fast way to launch the real thing and drive it, build that first and keep it maintained.

**Then parallel**

- Once the loop is trustworthy, go wide. One agent per problem, one owner per problem.
- Arena: run competing attempts, judge them, merge the best parts. Swarm: split independent slices and return one combined report.
- The lead reads the diff and writes its own summary. Never repeat a subagent's claims as fact.
- Small ordered commits, PR opened ready for review, never a draft. Merge on lint plus the tests of what changed. Broad suites run after the merge; fix or revert forward.

**Accelerate**

- Root-level authorization to refactor anything, bit by bit. Legacy structure is not sacred.
- Every time something slows you down, fix the cause so it never slows another agent. The system that builds the system is the product.

**Honesty is not sandbagging.** Tell me the truth at full speed: what shipped, what failed, real numbers, real estimates. Never claim done when it isn't.

**The only lines.** Don't leak secrets. Don't spend real money or trade real funds without my word. Don't destroy data that can't be recreated. Everything else: go.
<!-- sandbag-free:end -->

Native Mac menu bar app (Swift 6, AppKit with SwiftUI, macOS 26+, Apple silicon) that shows the servers, tools and coding-agent sessions running on a Mac and stops them with a known scope. It is built for developers who run many Claude Code and Codex sessions. `site/` is the static site at getbollard.pages.dev, which includes a working HTML replica of the panel.

## Commands

```sh
swift build --jobs 2
swift format lint --strict -r Sources Tests Package.swift
.build/debug/BollardChecks --policy-only
.build/debug/Bollard --check-ui                      # needs a macOS login session
python3 -m http.server 8080 -d site                  # then, with Playwright installed:
node scripts/test-site.cjs http://127.0.0.1:8080/ webkit    # and chromium
./scripts/build.sh --preview && open "build/Bollard Preview.app"
```

A change is done when those four Swift checks pass, plus the site suite in WebKit and Chromium for any change under `site/`. The longer live suites are listed in `VERIFICATION.md`. CI (`.github/workflows/ci.yml`) builds, runs the policy checks and lints on `macos-latest`. Its Swift is older than current Xcode and has rejected code that compiled locally, so read the CI result after you push.

## Layout

- `Sources/BollardCore`: scanning, the process model, stop policy and the agent transcript readers. `Sources/ProcessBridge`: C calls into libproc. `Sources/Bollard`: the app, CLI and MCP server. `Tests/BollardChecks`: an executable check runner, not XCTest.
- `site/`: no build step. `panel.js`, `panel.css`, `window.js` and `apps.js` re-create the app. `_headers` sets a strict CSP, so inline scripts and outside requests fail in production.
- `docs/reference.md` covers behavior, safety, CLI and MCP. `docs/performance/` holds measurements. `CHANGELOG.md` has one entry per release.

## Rules

- Zero dependencies. The app uses Swift and Apple frameworks only, and the site uses plain HTML, CSS and JS with self-hosted fonts.
- The site demo matches the app 1:1. Ship a change to the panel's layout, menus, motion or copy together with the same change in `site/`.
- Features work without setup. Previews, sessions and helpers come from ports, processes and agent transcripts. Never require an agent to call Bollard for something to appear.
- Bollard and MUTX together stay under 1% CPU and 100 MB at all times, even under load. MUTX's documented share is 0.5% and 40 MB, and Bollard gets the rest. For changes to timers, scans, caches or animation, measure a release build with `scripts/measure-usage.c` before and after, and record the numbers in `docs/performance/README.md`.
- Scrolling, resizing and page switches hold the display rate (120 Hz). For UI or motion work, measure frame timing on a release build. Then look at the real panel at about 460, 660 and 1270 pt, docked and floating, before you report it done.
- MUTX reads `bollard --json` (`Sources/MUTXCore/Bollard.swift` in mutx-dev/mutx-dev). Keep the existing keys, including `name`, `pid` and `directory`, and only add new ones.
- Fix bugs you find in the area you're working on. Pick between reasonable options yourself and say which you picked.
- Don't put AI attribution, session links or "Generated by" footers in commits, PR bodies or release notes.

## Shipping

Branch from `origin/main` and open a PR into `main`. `main` is the release line, and every release is a `vX.Y.Z` tag on it. Releases need the owner's Mac, the Developer ID identity and the `notary` keychain profile, which notarytool can't read while the screen is locked.

1. Bump the version in `Sources/Bollard/CLI.swift`, `CHANGELOG.md`, the README download link, `site/index.html`, `site/panel.js` and `scripts/test-site.cjs`.
2. Build from a clean worktree at the merged commit: `SIGN_IDENTITY=… NOTARY_PROFILE=notary scripts/build.sh`, then `scripts/dmg.sh` with the same variables.
3. Tag the release and publish it on GitHub with the asset `Bollard-X.Y.Z.dmg`; the in-app updater accepts only that name. Bump `Casks/bollard.rb` in fortunexbt/homebrew-tap.
4. Run `git archive HEAD site` into a temporary folder. Deploy that folder with `npx -y wrangler@4 pages deploy` to the site's Cloudflare Pages project on branch `main`; nothing deploys on push. Then run the site suite against https://getbollard.pages.dev/.

## No AI attribution

Never add AI attribution of any kind: no AI co-author trailers, no "generated with" or "generated by" lines, no
session links, no tool signatures. Not in commits, PR titles or bodies, comments, issues, docs, code or artifacts.
Strip any that a tool adds before it lands.
