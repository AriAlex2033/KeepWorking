#!/bin/bash
# Controller integration tests use local temporary files and in-memory fakes.
# No real sleep, display, IOKit assertion, fan, authorization or install calls.
set -euo pipefail
cd "$(dirname "$0")"
BUILD=".build/KWPowerTests"
mkdir -p "$BUILD/modules"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 \
  -module-cache-path "$BUILD/modules" \
  Sources/Power*.swift Sources/Panel*.swift Sources/ActivityLog.swift Sources/SessionScript.swift \
  Tests/Power/main.swift -o "$BUILD/controller"
"$BUILD/controller"
