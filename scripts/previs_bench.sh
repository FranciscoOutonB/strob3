#!/bin/bash
# Offline SceneKit sync test for the Xcode SwiftPM build layout on macOS.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --target FotonCore
bin="$(swift build --show-bin-path)"
work="$(mktemp -d)"
trap 'rm -f "$work/scene.swift" "$work/check"; rmdir "$work"' EXIT
# Keep the benchmark in the same Swift file as the private coordinator.
cat scripts/PrevisBench.swift Sources/Foton/TimerModes.swift Sources/Foton/Stage3DView.swift > "$work/scene.swift"
swiftc -O -parse-as-library -package-name foton -I "$bin" "$work/scene.swift" \
    "$bin/FotonCore.o" "$bin/FotonTiming.o" "$bin/FotonOutput.o" -o "$work/check"
"$work/check"
