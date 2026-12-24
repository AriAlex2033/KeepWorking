#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/fan-cache
out=$(mktemp -d .build/peer.XXXXXX)
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 -D LOCAL_COOLING -module-cache-path .build/fan-cache -framework IOKit \
    Sources/Cooling{Bridge,Wire,Hardware,Curve}.swift FanHelper/{Regulator,Trial,Local}.swift \
    Tests/Cooling/Loopback/main.swift -o "$out/cooling-peer"
/usr/bin/codesign --force --sign - --options runtime --identifier local.ari.LidStay "$out/cooling-peer"
"$out/cooling-peer"
