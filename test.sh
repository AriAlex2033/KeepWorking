#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -d /Applications/Xcode.app/Contents/Developer ]; then export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"; fi
mkdir -p "$PROJECT_DIR/.build/module-cache-v2"
xcrun swiftc -module-cache-path "$PROJECT_DIR/.build/module-cache-v2" \
  -framework IOKit "$PROJECT_DIR/Sources/PowerSupport.swift" "$PROJECT_DIR/Tests/main.swift" \
  -o "$PROJECT_DIR/.build/power-tests"
"$PROJECT_DIR/.build/power-tests"
/usr/bin/python3 "$PROJECT_DIR/Tests/test_session.py"
xcrun swiftc -module-cache-path "$PROJECT_DIR/.build/module-cache-v2" \
  "$PROJECT_DIR/Sources/PanelDriver.swift" "$PROJECT_DIR/Sources/PanelSession.swift" "$PROJECT_DIR/Sources/PanelProtection.swift" \
  "$PROJECT_DIR/Tests/Panel/main.swift" -o "$PROJECT_DIR/.build/panel-tests"
"$PROJECT_DIR/.build/panel-tests"

xcrun swiftc -swift-version 5 -module-cache-path "$PROJECT_DIR/.build/module-cache-v2" \
  "$PROJECT_DIR/Sources/PanelAudit.swift" "$PROJECT_DIR/Tests/Panel/Audit/main.swift" \
  -o "$PROJECT_DIR/.build/panel-audit-tests"
"$PROJECT_DIR/.build/panel-audit-tests"
/usr/bin/python3 -B "$PROJECT_DIR/Tests/Panel/Audit/test_dual.py"
/usr/bin/python3 -B "$PROJECT_DIR/Tests/Panel/Audit/test_decision.py"
bash "$PROJECT_DIR/test-power.sh"
/usr/bin/python3 -B "$PROJECT_DIR/Tests/Power/test_idle.py"
bash "$PROJECT_DIR/Tests/Cooling/run.sh"
bash "$PROJECT_DIR/Tests/Cooling/Loopback/run.sh"
xcrun swiftc -swift-version 5 -module-cache-path "$PROJECT_DIR/.build/module-cache-v2" "$PROJECT_DIR/Sources/MascotMotion.swift" "$PROJECT_DIR/Sources/Telemetry.swift" "$PROJECT_DIR/Tests/Mascot/main.swift" -o "$PROJECT_DIR/.build/motion-tests"
"$PROJECT_DIR/.build/motion-tests"

bash "$PROJECT_DIR/Tests/History/run.sh"
bash "$PROJECT_DIR/Tests/Power/run-helper.sh"
bash "$PROJECT_DIR/Tests/Shared/run.sh"
