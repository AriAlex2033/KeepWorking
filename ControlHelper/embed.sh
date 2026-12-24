#!/bin/bash
# Stage one signed, on-demand SMAppService daemon. No registration at build time.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
APP="${1:?Expected staging app path}/Contents"
ID=local.ari.LidStay.Control
test -n "${KW_SIGN_IDENTITY:-}" && test "$KW_SIGN_IDENTITY" != "-"
mkdir -p "$APP/Library/LaunchDaemons" "$APP/MacOS" "$ROOT/.build/control-cache"
cp "$HERE/$ID.plist" "$APP/Library/LaunchDaemons/"
cp "$ROOT/FanHelper/Cooling.tsv" "$APP/Resources/"
plutil -lint "$APP/Library/LaunchDaemons/$ID.plist"
xcrun swiftc -j 2 -swift-version 5 -target arm64-apple-macosx13.0 -O \
  -D SHARED_CONTROL -D COOLING_DAEMON \
  -module-cache-path "$ROOT/.build/control-cache" -framework IOKit -framework Security \
  "$ROOT"/Sources/{PowerBridge,PowerSupport,CoolingHardware,CoolingCurve,CoolingBridge,CoolingWire}.swift \
  "$ROOT"/FanHelper/{Board,Regulator,Trial}.swift "$HERE/FanService.swift" \
  "$ROOT"/PowerHelper/{Journal,Lease,main}.swift -o "$APP/MacOS/KWControl"
/usr/bin/codesign --force --sign "$KW_SIGN_IDENTITY" --timestamp=none --options runtime --identifier "$ID" "$APP/MacOS/KWControl"
/usr/bin/codesign --verify --strict "$APP/MacOS/KWControl"
