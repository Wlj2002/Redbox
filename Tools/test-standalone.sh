#!/bin/bash
# No real account, screen capture, camera access or user clipboard needed.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${REDBOX_TEST_OUTPUT:-$PWD/.build/standalone-tests}"
cache="${REDBOX_MODULE_CACHE:-${TMPDIR:-/tmp}/redbox-macos-cache-$UID}"
mkdir -p "$out" "$cache"
cache="$(cd "$cache" && pwd -P)"
flags=(-swift-version 5 -module-cache-path "$cache" -D REDBOX_STANDALONE)
for arch in arm64 x86_64; do
    xcrun swiftc "${flags[@]}" -warnings-as-errors -target "$arch-apple-macos14.0" -typecheck \
        Sources/{Eyes,GazeModel,Tracking,Camera,Session,Views}.swift Standalone/*.swift
    echo "PASS typecheck $arch"
done
xcrun swiftc "${flags[@]}" Standalone/Capture.swift Tests/StandaloneCapture.swift -o "$out/capture"
xcrun swiftc "${flags[@]}" Standalone/Catalog.swift Tests/StandaloneCatalog.swift -o "$out/catalog"
xcrun swiftc "${flags[@]}" Standalone/{Capture,Images,Shortcut,Welcome}.swift Tests/StandaloneControls.swift -o "$out/controls"
"$out/catalog"
if [[ "${REDBOX_UI_TESTS:-0}" == 1 ]]; then
    "$out/capture" --vision
    "$out/controls" "$out" "${REDBOX_RESOURCES:-.}/Redbox.icns"
    xcrun swiftc "${flags[@]}" -D REDBOX_TESTS -D REDBOX_WORKSPACE_TEST Standalone/{Catalog,Capture,Workspace}.swift \
        Tests/StandaloneWorkspace.swift -o "$out/workspace"
    "$out/workspace" "${REDBOX_RESOURCES:-$PWD}"
else
    "$out/capture"
    "$out/controls"
fi
node Tests/GazeOverlay.js
