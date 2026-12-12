#!/bin/zsh
# Installs build/Bollard.app into /Applications, relaunches it, and links the CLI.
set -euo pipefail
cd "${0:A:h:h}"
binary="build/Bollard.app/Contents/MacOS/Bollard"
[[ -f "$binary" ]] || { echo "run scripts/build.sh first"; exit 1; }
if [[ -n "$(find Sources Resources -newer "$binary" -type f 2>/dev/null)" ]]; then
  echo "build/Bollard.app is older than the sources; run scripts/build.sh again"; exit 1
fi
codesign --verify --deep --strict build/Bollard.app
[[ "$(plutil -extract CFBundleIdentifier raw build/Bollard.app/Contents/Info.plist)" == "com.fortunexbt.bollard" ]] || {
  echo "This bundle is not the regular Bollard app."; exit 1
}
stage=$(mktemp -d /Applications/.Bollard-install.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
ditto build/Bollard.app "$stage/Bollard.app"
codesign --verify --deep --strict "$stage/Bollard.app"
# Match the bundle and its actual GUI launch arguments. The MCP and CLI share the executable.
swift - "$stage/Bollard.app" <<'SWIFT'
import AppKit
import Darwin
let destination = "/Applications/Bollard.app"
let binary = destination + "/Contents/MacOS/Bollard"
func launchedAsMenu(_ pid: pid_t) -> Bool {
  let probe = Process()
  probe.executableURL = URL(fileURLWithPath: "/bin/ps")
  probe.arguments = ["-ww", "-p", String(pid), "-o", "command="]
  let pipe = Pipe()
  probe.standardOutput = pipe
  do { try probe.run() } catch { return false }
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  probe.waitUntilExit()
  let command = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
  return probe.terminationStatus == 0 && [binary, binary + " --show", binary + " --enable-login"].contains(command)
}
let menus = NSRunningApplication.runningApplications(withBundleIdentifier: "com.fortunexbt.bollard").filter {
  $0.bundleURL?.path == destination && $0.activationPolicy == .accessory && launchedAsMenu($0.processIdentifier)
}
for app in menus { app.terminate() }
let deadline = Date().addingTimeInterval(5)
while menus.contains(where: { !$0.isTerminated }) {
  if Date() >= deadline {
    FileHandle.standardError.write(Data("Bollard is still busy. Try again when it has finished.\n".utf8))
    exit(1)
  }
  RunLoop.main.run(until: Date().addingTimeInterval(0.1))
}
let replacement = CommandLine.arguments[1]
let exists = FileManager.default.fileExists(atPath: destination)
let flags = exists ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL)
if renamex_np(replacement, destination, flags) != 0 { perror("Install Bollard"); exit(1) }
SWIFT
codesign --verify --deep --strict /Applications/Bollard.app
mkdir -p ~/.local/bin
ln -sfn /Applications/Bollard.app/Contents/MacOS/Bollard ~/.local/bin/bollard
open -a /Applications/Bollard.app
echo "installed $(defaults read /Applications/Bollard.app/Contents/Info.plist CFBundleShortVersionString); CLI at ~/.local/bin/bollard"
