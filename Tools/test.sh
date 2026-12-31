#!/bin/bash
# Read-only tests against local sources and, optionally, public test fixtures.
# The camera is never used. Only REDBOX_TEST_HS=1 contacts Hammerspoon.
set -euo pipefail
cd "$(dirname "$0")/.."
cache="${REDBOX_MODULE_CACHE:-$PWD/.build/modules}"
out="$PWD/.build/check"
mkdir -p "$cache" "$out"
cache="$(cd "$cache" && pwd -P)"
flags=(-swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$cache" -O)
model=(Sources/Eyes.swift Sources/GazeModel.swift Sources/Tracking.swift)
camera=("${model[@]}" Sources/Camera.swift)
session=("${camera[@]}" Sources/Session.swift)
xcrun swiftc "${flags[@]}" -typecheck Sources/*.swift
plutil -lint Resources/Info.plist Resources/camera.entitlements
node --check Resources/redbox_gaze.js
node Tests/GazeOverlay.js
xcrun swiftc "${flags[@]}" "${model[@]}" Tests/ModelTests.swift -o "$out/model"
"$out/model"
xcrun swiftc "${flags[@]}" "${session[@]}" Tests/SessionTests.swift -o "$out/session"
"$out/session"
if [[ -n "${REDBOX_NASA_SAMPLE:-}" ]]; then
  xcrun swiftc "${flags[@]}" "${camera[@]}" Tests/VisionFixture.swift -o "$out/vision"
  "$out/vision" "$REDBOX_NASA_SAMPLE"
fi
if [[ -n "${REDBOX_EYE_DATA:-}" ]]; then
  xcrun swiftc "${flags[@]}" "${model[@]}" Tests/CropDiagnostic.swift -o "$out/crops"
  "$out/crops" "$REDBOX_EYE_DATA"
fi
if [[ "${REDBOX_RENDER_UI:-0}" == 1 ]]; then
  xcrun swiftc "${flags[@]}" "${session[@]}" Sources/Views.swift Tests/ViewSmoke.swift -o "$out/views"
  "$out/views" "$out"
fi
if [[ "${REDBOX_TEST_HS:-0}" == 1 ]]; then
  xcrun swiftc "${flags[@]}" Sources/GazeModel.swift Sources/Bridge.swift "$PWD/Tests/BridgeProbe.swift" -o "$out/bridge"
  "$out/bridge"
fi
