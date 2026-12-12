#!/bin/zsh
# Builds an Apple silicon, hardened-runtime Bollard.app in build/.
# Ad-hoc signed by default, which is enough to run locally and in CI.
#
# Release, from a clean checkout (one-time: xcrun notarytool store-credentials <profile> ...):
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=<profile> scripts/build.sh
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=<profile> scripts/dmg.sh
# A Developer ID identity gets a secure timestamp, which notarization requires. Ad-hoc signing
# cannot be timestamped. NOTARY_PROFILE zips the app, submits it with notarytool and staples the
# ticket to the app. Website loads are user-initiated and run in WebKit. No special entitlements.
# --preview creates a separate, ad-hoc signed build and never submits it to the notary service.
set -euo pipefail
cd "${0:A:h:h}"
[[ $# == 0 || ( $# == 1 && "$1" == "--preview" ) ]] || { echo "usage: scripts/build.sh [--preview]"; exit 2; }
version=$(grep -m1 'let version = ' Sources/Bollard/CLI.swift | sed 's/.*"\(.*\)".*/\1/')
build=$(git rev-list --count HEAD 2>/dev/null || echo 1)
swift build --jobs 2 -c release --product Bollard --triple arm64-apple-macosx26.0
bin=$(swift build -c release --product Bollard --triple arm64-apple-macosx26.0 --show-bin-path)
name="Bollard"
identifier="com.fortunexbt.bollard"
if [[ "${1:-}" == "--preview" ]]; then
  name="Bollard Preview"
  identifier="$identifier.preview"
  unset SIGN_IDENTITY NOTARY_PROFILE
fi
mkdir -p "$PWD/build"
destination="$PWD/build/$name.app"
stage=$(mktemp -d "$PWD/build/.assemble.XXXXXXXX")
cleanup_bollard_stage() {
  if [[ -d "$stage/previous.app" && ! -e "$destination" ]]; then
    mv "$stage/previous.app" "$destination" || return 1
  fi
  rm -rf "$stage"
}
trap cleanup_bollard_stage EXIT
app="$stage/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Bollard" "$app/Contents/MacOS/Bollard"
cp Resources/Bollard.icns Resources/MenuBarIcon.pdf "$app/Contents/Resources/"
# The layered icon becomes Assets.car, which keeps Liquid Glass and the dark, clear and tinted
# looks. actool also writes its own .icns, which is discarded: the committed one is what Finder
# shows for the disk image.
icon_out="$stage/icons"
mkdir -p "$icon_out"
xcrun actool "$PWD/Resources/Bollard.icon" --compile "$icon_out" --output-format human-readable-text \
  --notices --warnings --errors --platform macosx --target-device mac --minimum-deployment-target 26.0 \
  --app-icon Bollard --include-all-app-icons --output-partial-info-plist "$icon_out/partial.plist" >/dev/null
cp "$icon_out/Assets.car" "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Bollard</string>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundleIconFile</key><string>Bollard</string>
<key>CFBundleIconName</key><string>Bollard</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>Local discovery. No telemetry.</string>
</dict></plist>
PLIST
xattr -cr "$app"
identity="${SIGN_IDENTITY:--}"
timestamp=--timestamp
[[ "$identity" == "-" ]] && timestamp=--timestamp=none
codesign --force --options runtime "$timestamp" --sign "$identity" "$app"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  [[ "$identity" != "-" ]] || { echo "NOTARY_PROFILE needs SIGN_IDENTITY"; exit 1; }
  zip="build/Bollard-$version.zip"
  rm -f "$zip"
  ditto -c -k --keepParent "$app" "$zip"
  xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait
  rm -f "$zip"
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
fi
codesign --verify --deep --strict "$app"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/previous.app"; fi
mv "$app" "$destination"
app="$destination"
file "$app/Contents/MacOS/Bollard"
printf '%s\n' "$app"
