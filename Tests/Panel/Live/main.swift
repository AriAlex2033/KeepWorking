import Foundation
import CoreGraphics

// Explicit foreground bench. Never switches display modes, brightness, fan or
// power settings and never synthesizes a lid close, user activity or keypress.
func stableOpen() -> PanelSnapshot? {
    guard let user = CGSessionCopyCurrentDictionary() as? [String:Any],
          user["CGSSessionScreenIsLocked"] as? Bool != true,
          user[kCGSessionOnConsoleKey] as? Bool == true,
          ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
          PanelDriver.lidIsClosed() == false,
          let s = PanelDriver.snapshot(), s.onlineBuiltIn != nil, s.hasAwakeBuiltIn, s.activeBuiltIn else { return nil }
    return s
}
func check() -> Bool {
    guard CommandLine.arguments == [CommandLine.arguments[0],"--open-panel"],getuid() != 0,
          let first = stableOpen() else { print("SKIP: requires an unlocked, open, active portable"); return false }
    let clock = { ProcessInfo.processInfo.systemUptime }
    let now = clock()
    let angle = LidAngleMonitor.currentAngle()
    print("Apple angle sensor read:", angle != nil, "time (ms):", String(format:"%.2f",1000*(clock()-now)))
    print("External active:",first.onlineExternal,"compatible display assertions:",PanelProtection.supported)
    if first.externalCount == 0 {
        let solo = PanelProtection { _ in fatalError("A solo display never needs a private hold") }
        solo.update(first,open:true,requested:true,now:clock())
        guard !solo.isHeld, stableOpen() == first else { return false }
        print("PASS: real open solo panel, no extra hold. No lid-close or physical light measurement.")
        return true
    }
    guard PanelProtection.supported else { return false }
    let monitor = LidAngleMonitor()
    let protection = PanelProtection()
    defer { monitor.stop(); protection.reset() }
    var closeSeen = false
    monitor.watch(angle != nil) { closeSeen = true }
    for i in 1...3 {
        guard let s = stableOpen(),s == first,!closeSeen else { return false }
        let start = clock()
        protection.update(s,open:true,requested:true,now:start)
        let took = clock()-start
        guard protection.isHeld else { print("No active request"); return false }
        for _ in 0..<6 {
            RunLoop.main.run(until:Date().addingTimeInterval(0.08))
            guard let current = stableOpen(),current == first,!closeSeen else { return false }
            protection.update(current,open:true,requested:true,now:clock())
            guard protection.isHeld else { return false }
        }
        protection.update(first,open:true,requested:false,now:clock())
        guard !protection.isHeld else { return false }
        print("Cycle \(i) acquired in", String(format:"%.2f ms",1000*took), "and released, topology stable")
    }
    monitor.stop()
    guard stableOpen() == first, !closeSeen else { return false }
    print("PASS: real open-panel request and cancellation only. No lid-close or physical light measurement.")
    return true
}
exit(check() ? 0:2)
