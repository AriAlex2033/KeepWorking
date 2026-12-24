#!/bin/bash
# Only bundle and sign. Never register, start, or authorize a service at build time.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(dirname "$HERE")/Sources"
APP="${1:?Expected staging app path}/Contents"
ID=local.ari.LidStay.Cooling
mkdir -p "$APP/Resources" "$APP/MacOS" "$APP/Library/LaunchDaemons" "$HERE/../.build/fan-cache"
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
cp "$HERE/Cooling.tsv" "$APP/Resources/"
cp "$HERE/$ID.plist" "$APP/Library/LaunchDaemons/"
plutil -lint "$APP/Library/LaunchDaemons/$ID.plist"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 -O -D COOLING_DAEMON \
  -module-cache-path "$HERE/../.build/fan-cache" -framework Security -framework IOKit \
  "$SRC/CoolingHardware.swift" "$SRC/CoolingCurve.swift" "$SRC/CoolingBridge.swift" \
  "$SRC/CoolingWire.swift" "$HERE/Board.swift" "$HERE/Regulator.swift" "$HERE/Trial.swift" "$HERE/Local.swift" "$HERE/main.swift" "${@:2}" -o "$APP/MacOS/KWCooling"
/usr/bin/codesign --force --sign "${KW_SIGN_IDENTITY:--}" --options runtime --identifier "$ID" "$APP/MacOS/KWCooling"
/usr/bin/codesign --verify --strict "$APP/MacOS/KWCooling"
