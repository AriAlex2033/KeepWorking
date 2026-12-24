#!/bin/bash
# Stage only. No registration, service launch or privileges during packaging.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
APP="${1:?Expected staging app path}/Contents"
ID=local.ari.LidStay.Power
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
mkdir -p "$APP/MacOS" "$APP/Library/LaunchDaemons" "$ROOT/.build/power-cache"
cp "$HERE/$ID.plist" "$APP/Library/LaunchDaemons/"
plutil -lint "$APP/Library/LaunchDaemons/$ID.plist"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 -O \
  -module-cache-path "$ROOT/.build/power-cache" -framework Security -framework IOKit \
  "$ROOT/Sources/PowerBridge.swift" "$ROOT/Sources/PowerSupport.swift" \
  "$HERE/Journal.swift" "$HERE/Lease.swift" "$HERE/main.swift" -o "$APP/MacOS/KWPower"
/usr/bin/codesign --force --sign "${KW_SIGN_IDENTITY:--}" --options runtime --identifier "$ID" "$APP/MacOS/KWPower"
/usr/bin/codesign --verify --strict "$APP/MacOS/KWPower"
