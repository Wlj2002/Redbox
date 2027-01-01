#!/bin/bash
# Build a self-contained drag-to-Applications disk image and verify its contents.
# Only our own temporary directories are mounted or cleaned up.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${REDBOX_OUTPUT:-$PWD/.build/standalone}"
dest="$(cd "$dest" && pwd -P)"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Standalone/Info.plist)
name="Redbox-$version-macOS-universal"
stage="$(mktemp -d "${TMPDIR:-/tmp}/redbox-disk.XXXXXX")"
mounted=false
cleanup() {
  if "$mounted"; then hdiutil detach "$stage/mnt" >/dev/null || return 1; fi
  if [[ -d "$stage" && "$stage" == */redbox-disk.?????? ]]; then /bin/rm -rf -- "$stage"; fi
}
trap cleanup EXIT
mkdir "$stage/root" "$stage/mnt"
ditto -x -k "$dest/$name.zip" "$stage/root"
codesign --verify --strict --deep --all-architectures "$stage/root/Redbox.app"
ln -s /Applications "$stage/root/Applications"
cp Standalone/Guide.html "$stage/root/安装与使用说明.html"
python3 Tools/portable.py "$stage/root/Redbox-Offline.html"
hdiutil create -quiet -srcfolder "$stage/root" -volname "Redbox $version" -fs HFS+ -format UDZO "$stage/$name.dmg"
if [[ -n "${REDBOX_NOTARY_PROFILE:-}" && -n "${REDBOX_SIGNING_IDENTITY:-}" && "$REDBOX_SIGNING_IDENTITY" != "-" ]]; then
  codesign --sign "$REDBOX_SIGNING_IDENTITY" --timestamp "$stage/$name.dmg"
  xcrun notarytool submit "$stage/$name.dmg" --keychain-profile "$REDBOX_NOTARY_PROFILE" --wait
  xcrun stapler staple "$stage/$name.dmg"
  xcrun stapler validate "$stage/$name.dmg"
fi
hdiutil verify -quiet "$stage/$name.dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$stage/mnt" -quiet "$stage/$name.dmg"
mounted=true
codesign --verify --strict --deep --all-architectures "$stage/mnt/Redbox.app"
xcrun lipo "$stage/mnt/Redbox.app/Contents/MacOS/Redbox" -verify_arch arm64 x86_64
test "$(readlink "$stage/mnt/Applications")" = /Applications
diff -qr "$stage/root/Redbox.app" "$stage/mnt/Redbox.app"
cmp "$stage/root/Redbox-Offline.html" "$stage/mnt/Redbox-Offline.html"
cmp Standalone/Guide.html "$stage/mnt/安装与使用说明.html"
hdiutil detach -quiet "$stage/mnt"
mounted=false
mv "$stage/root/Redbox-Offline.html" "$dest/"
mv "$stage/$name.dmg" "$dest/"
(cd "$dest"; shasum -a 256 "$name.dmg" "$name.zip" Redbox-Offline.html > SHA256SUMS.txt; cat SHA256SUMS.txt)
