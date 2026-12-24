#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
# No helper entry point, pmset, real launchd registration, or administrator prompt.
BUILD="${POWER_TEST_BUILD:-.build/KWPowerTests}"
mkdir -p "$BUILD/modules"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 \
  -module-cache-path "$BUILD/modules" \
  Sources/PowerSupport.swift Sources/PowerBridge.swift Sources/PowerService.swift Sources/SessionScript.swift \
  PowerHelper/Journal.swift PowerHelper/Lease.swift Tests/Power/Helper/main.swift -o "$BUILD/helper-tests"
/usr/bin/codesign --force --sign - --identifier local.ari.LidStay "$BUILD/helper-tests"
"$BUILD/helper-tests"
