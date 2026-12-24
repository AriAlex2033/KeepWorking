#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
mkdir -p .build/module-cache-v2
fixtures="$(mktemp -d .build/history.XXXXXX)"
trap 'rm -rf "$fixtures"' EXIT
cp Resources/*.json Resources/*.tsv "$fixtures/"
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache-v2 \
  Sources/Language.swift Sources/ActivityLog.swift Sources/HistorySummary.swift \
  Tests/History/main.swift -o "$fixtures/history-tests"
TZ=UTC "$fixtures/history-tests"
