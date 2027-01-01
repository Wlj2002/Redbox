#!/bin/bash
# Builds both slices and packages only the runtime resources listed below.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${REDBOX_OUTPUT:-$PWD/.build/standalone}"
cache="${REDBOX_MODULE_CACHE:-${TMPDIR:-/tmp}/redbox-macos-cache-$UID}"
mkdir -p "$dest" "$cache"
dest="$(cd "$dest" && pwd -P)"
cache="$(cd "$cache" && pwd -P)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/redbox-build.XXXXXX")"
trap 'if [[ -n "$stage" && -d "$stage" && "$stage" == */redbox-build.?????? ]]; then /bin/rm -rf -- "$stage"; fi' EXIT
app="$stage/Redbox.app"
res="$app/Contents/Resources"
mkdir -p "$res" "$app/Contents/MacOS"
src=(Sources/{Eyes,GazeModel,Tracking,Camera,Session,Views}.swift Standalone/*.swift)
for arch in arm64 x86_64; do
  echo "Building $arch"
  xcrun swiftc -O -whole-module-optimization -swift-version 5 -D REDBOX_STANDALONE \
    -target "$arch-apple-macos14.0" -module-cache-path "$cache" -module-name Redbox \
    -file-prefix-map "$PWD"=. -debug-prefix-map "$PWD"=. \
    "${src[@]}" -o "$stage/Redbox-$arch"
done
xcrun lipo -create "$stage/Redbox-arm64" "$stage/Redbox-x86_64" -output "$app/Contents/MacOS/Redbox"
xcrun lipo "$app/Contents/MacOS/Redbox" -verify_arch arm64 x86_64
xcrun swiftc -module-cache-path "$cache" Tools/RedboxIcon.swift -o "$stage/icon"
"$stage/icon" "$stage/Redbox.iconset"
iconutil --convert icns "$stage/Redbox.iconset" --output "$res/Redbox.icns"
cp Standalone/Info.plist "$app/Contents/"
cp plugin/redbox_{editor.html,editor.js,edges.js,render.js,picker.html} Resources/redbox_gaze.js Standalone/Guide.html "$res/"
plutil -lint "$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
identity="${REDBOX_SIGNING_IDENTITY:--}"
flags=(--force --sign "$identity" --options runtime --entitlements Resources/camera.entitlements)
if [[ "$identity" != "-" ]]; then flags+=(--timestamp); fi
codesign "${flags[@]}" "$app"
codesign --verify --strict --deep --all-architectures "$app"
if [[ -n "${REDBOX_NOTARY_PROFILE:-}" && "$identity" != "-" ]]; then
  ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/notary.zip"
  xcrun notarytool submit "$stage/notary.zip" --keychain-profile "$REDBOX_NOTARY_PROFILE" --wait
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
fi
zipfile="Redbox-$version-macOS-universal.zip"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/$zipfile"
mv "$stage/$zipfile" "$dest/$zipfile"
echo "$dest/$zipfile"
