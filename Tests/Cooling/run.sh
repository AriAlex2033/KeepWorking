#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
mkdir -p .build/fan-cache
SWIFT=(xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 -module-cache-path .build/fan-cache -framework IOKit)
printf 'let bundledCoolingSHA256 = "%064d"\n' 0 > .build/fan-cache/Digest.swift
"${SWIFT[@]}" -D LOCAL_COOLING Sources/Cooling*.swift Sources/Language.swift Sources/PowerSupport.swift .build/fan-cache/Digest.swift FanHelper/Regulator.swift FanHelper/Trial.swift Tests/Cooling/main.swift -o .build/cooling-tests
.build/cooling-tests
if [[ "${1:-}" == --read-only ]]; then
    "${SWIFT[@]}" Sources/CoolingHardware.swift Sources/CoolingCurve.swift Tests/Cooling/Probe.swift -o .build/cooling-probe
    .build/cooling-probe
fi
/usr/bin/osacompile -l AppleScript -o .build/fan-cache/approval.scpt .build/fan-cache/approval.applescript
