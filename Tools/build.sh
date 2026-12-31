#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
cache="${REDBOX_MODULE_CACHE:-$PWD/.build/modules}"
mkdir -p "$cache"
cache="$(cd "$cache" && pwd -P)"
# File Provider may attach FinderInfo to a bundle in Documents during signing.
# Sign a fresh bundle in the local temporary directory and archive it there.
stage="$(mktemp -d "${TMPDIR:-/tmp}/redbox-package-XXXXXX")"
app="$stage/红框眼动.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -target arm64-apple-macos14.0 -swift-version 5 -module-cache-path "$cache" -O \
    -whole-module-optimization Sources/*.swift -o "$app/Contents/MacOS/RedboxGaze"
xcrun swiftc -module-cache-path "$cache" Tools/Icon.swift -o "$stage/icon"
"$stage/icon" "$stage/RedboxGaze.iconset"
iconutil --convert icns "$stage/RedboxGaze.iconset" --output "$app/Contents/Resources/RedboxGaze.icns"
cp Resources/Info.plist "$app/Contents/"
cp Resources/redbox_gaze.js Resources/redbox_bridge.lua "$app/Contents/Resources/"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --options runtime --entitlements Resources/camera.entitlements "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/Redbox-Gaze.zip"
mv "$stage/Redbox-Gaze.zip" .build/
if [[ -e .build/红框眼动.app ]]; then mv .build/红框眼动.app "$stage/previous.app"; fi
ditto -x -k .build/Redbox-Gaze.zip .build
codesign --verify --deep .build/红框眼动.app
# Remove only the disposable files created above, including the preceding build.
case "$stage" in
    "${TMPDIR:-/tmp}"/redbox-package-??????) /bin/rm -rf -- "$stage" ;;
esac
printf 'Built %s\n' "$PWD/.build/红框眼动.app"
