#!/bin/bash
set -eu -o pipefail
cd "$(dirname "$0")/../../.."
test "${1:-}" = --open-panel
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
mkdir -p .build/module-cache-v2
d=$(mktemp -d .build/panel-live.XXXXXX)
xcrun clang -target arm64-apple-macosx13.0 -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -fobjc-arc -O2 -c Sources/PanelHold.m -o "$d/PanelHold.o"
xcrun swiftc -target arm64-apple-macosx13.0 -O -module-cache-path .build/module-cache-v2 -swift-version 5 -D KW_PANEL_HOLD \
    -import-objc-header Sources/PanelHold.h -framework AppKit -framework QuartzCore -framework IOKit "$d/PanelHold.o" \
    Sources/PanelDriver.swift Sources/PanelProtection.swift Tests/Panel/Live/main.swift -o "$d/Live"
"$d/Live" --open-panel
