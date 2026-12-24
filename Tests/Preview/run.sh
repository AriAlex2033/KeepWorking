#!/bin/bash
# The test bundle never launches the real AppDelegate. All power/log APIs are
# in diagnostics mode. Sensors are read only, using an isolated bundle ID.
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/module-cache-v2 "设计/2.0-第二阶段-Beta8"
d=$(mktemp -d .build/preview.XXXXXX)
res="$d/Preview.app/Contents/Resources"
exe="$d/Preview.app/Contents/MacOS/LidStay"
mkdir -p "$res" "$(dirname "$exe")"
sed 's/local.ari.LidStay/local.ari.KWPreview/' Resources/Info.plist > "$d/Preview.app/Contents/Info.plist"
cp Resources/{AppIcon.icns,Ari.png} Resources/*.tsv Resources/*.json FanHelper/Cooling.tsv "$res/"
printf 'let bundledSessionScriptSHA256 = "diagnostic"\n' > "$d/Digest.swift"
printf 'let bundledCoolingSHA256 = "diagnostic"\n' >> "$d/Digest.swift"
src=()
for f in Sources/*.swift; do if [[ "$f" != Sources/main.swift ]]; then src+=("$f"); fi; done
xcrun swiftc -j 2 -swift-version 5 -D SHARED_CONTROL -D KW_MOTION_TEST -target arm64-apple-macosx13.0 -module-cache-path "$PWD/.build/module-cache-v2" "${src[@]}" "$d/Digest.swift" Tests/Preview/*.swift -o "$exe"
if [[ "${1:-}" == --panda ]]; then
    "$exe" "$PWD/设计/2.0-第二阶段-Beta8" 1 panda
    exit 0
fi
if [[ "${1:-}" == --dashboard ]]; then
    "$exe" "$PWD/设计/2.0-第二阶段-Beta8" 1 panel
    exit 0
fi
if [[ "${1:-}" == --bench ]]; then
    "$exe" "$PWD/设计/2.0-第二阶段-Beta8" 1 bench
    exit 0
fi
if [[ "${1:-}" == --navigation ]]; then
    "$exe" "$PWD/设计/2.0-第二阶段-Beta8" 1 navigation
    exit 0
fi
"$exe" "$PWD/设计/2.0-第二阶段-Beta8" 1 poses
"$exe" "$PWD/设计/2.0-第二阶段-Beta8" 1 verify 0 1 2 3 4 5 10 20 30 motion
"$exe" "$PWD/设计/2.0-第二阶段-Beta8" 6 small 0 1 2 3 4 5
