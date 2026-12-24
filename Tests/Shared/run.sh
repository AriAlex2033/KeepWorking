#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/control-cache
xcrun swiftc -swift-version 5 -D SHARED_CONTROL -target arm64-apple-macosx13.0 \
  -module-cache-path .build/control-cache -framework IOKit -framework Security -framework ServiceManagement \
  Sources/{PowerBridge,PowerService,SessionScript,SharedControl,CoolingBridge,CoolingSession,CoolingCurve,CoolingWire,CoolingHardware}.swift \
  Tests/Shared/{Relaunch,main}.swift -o .build/test-shared
.build/test-shared
xcrun swiftc -swift-version 5 -D SHARED_CONTROL -D CONTROL_TEST_BOARD -target arm64-apple-macosx13.0 \
  -module-cache-path .build/control-cache -framework IOKit -framework Security \
  Sources/{PowerBridge,CoolingBridge,CoolingWire,CoolingCurve,CoolingHardware}.swift \
  FanHelper/{Regulator,Trial}.swift ControlHelper/FanService.swift \
  Tests/Shared/Backend/main.swift -o .build/shared-backend
.build/shared-backend
