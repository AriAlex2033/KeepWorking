import Foundation
import CoreGraphics

let bundledSessionScriptSHA256 = "disabled"
func tr(_ value: String) -> String { value }
let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: dir) }

final class Rig: PowerGuarding {
    var power = PowerSnapshot(sleepDisabled: false, lidClosed: false, onBattery: false, batteryPercent: 50)
    var panel = PanelSnapshot(onlineBuiltIn: 42, onlineExternal: true, hasAwakeBuiltIn: true)
    var thermal = ProcessInfo.ThermalState.nominal
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var time = 0.0
    var changes: [Bool] = []
    var reportStep: ((String) -> Void)?
    var ids: [UInt32: Bool] = [:]
    var wakes = 0
    var next: UInt32 = 0
    var pending = false
    var running = false
    var ownsActiveSession = false
    var original: Bool?
    var starts = 0
    var expire = false
    var delayedStop = false
    var confirmationFails = false
    var onFinish: ((PowerSessionResult) -> Void)?
    var denyDisplay = false
    var helperState: PowerHelperState = .local
    var registrations = [Bool]()
    var acquisitions = [CGDirectDisplayID]()
    var releases = 0
    func start(recover: Bool, allowRegistration: Bool, completion: @escaping (PowerSessionResult) -> Void) {
        registrations.append(allowRegistration)
        start(recover:recover, completion:completion)
    }
    var isLocked = false
    func advance(_ dt: Double) { time += dt; now = now.addingTimeInterval(dt) }
    func start(recover: Bool, completion: @escaping (PowerSessionResult) -> Void) {
        precondition(!running)
        starts += 1
        onFinish = completion
        running = true
        if recover { requestStop(); return }
        original = power.sleepDisabled
        pending = true
        ownsActiveSession = true
        power = PowerSnapshot(sleepDisabled: true, lidClosed: power.lidClosed, onBattery: power.onBattery, batteryPercent: power.batteryPercent)
    }
    func heartbeat() throws {
        reportStep?("heartbeat")
        if expire { throw CocoaError(.fileWriteUnknown) }
        precondition(running)
    }
    func requestStop() {
        if delayedStop { return }
        if !confirmationFails {
            power = PowerSnapshot(sleepDisabled: original, lidClosed: power.lidClosed, onBattery: power.onBattery, batteryPercent: power.batteryPercent)
        }
        running = false
        pending = false
        ownsActiveSession = false
        let result = onFinish
        onFinish = nil
        result?(.finished)
    }
    func controller(logURL: URL, diagnostics: Bool = false, defaults: UserDefaults? = nil) -> PowerController {
        let inputs = PowerEnvironment(now: { self.now }, uptime: { self.time }, power: { self.power },
                                      thermal: { self.reportStep?("thermal"); return self.thermal },
                                      panel: { self.reportStep?("panel"); return self.panel }, canConfigure: { true },
                                      isLocked: { self.reportStep?("lock"); return self.isLocked })
        let fake = AwakeAssertions(backend: .init(acquire: { display in
            if display && self.denyDisplay { throw CocoaError(.fileReadUnknown) }
            self.next += 1
            self.ids[self.next] = display
            return self.next
        }, valid: { self.reportStep?("assertion"); return self.ids[$0] != nil },
           release: { self.ids[$0] = nil }, wake: { self.wakes += 1; return 0 }))
        return PowerController(inputs: inputs, guardian: self, assertions: fake, panel: PanelSession { id, on in
            precondition(id == 42); self.reportStep?(on ? "connect" : "release"); self.changes.append(on); return true
        }, log: ActivityLog(directory: logURL, disabled: diagnostics, clock: { self.now }),
           defaults: defaults, diagnostics: diagnostics,
           protection:PanelProtection { id in
                self.acquisitions.append(id)
                return .init(active:{ true }, invalidate:{ self.releases += 1 })
           })
    }
}

func folder() -> URL { dir.appendingPathComponent(UUID().uuidString) }

// A system-only session must survive the same sporadic preference writer as
// a session with both switches on. No new permission, activity, or panel call.
for notify in [true, false] {
    let r = Rig()
    r.helperState = .enabled
    let p = r.controller(logURL: folder())
    p.toggle()
    p.refresh()
    let started = p.startedAt
    let assertion = r.ids
    precondition(p.isEnabled && !p.keepDisplayOn && assertion.count == 1)
    for _ in 0..<2 {
        r.advance(600)
        r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:false,batteryPercent:50)
        if notify { p.receive(.powerPreferences) } else { p.refresh() }
        precondition(p.repairingPower && p.isEnabled, "system-only session ended after preferences changed")
        p.refresh()
        precondition(!p.repairingPower && p.isEnabled && p.startedAt == started)
        precondition(p.sleepDisabled == true && r.ids == assertion && !p.displayActive)
    }
    precondition(r.registrations == [true,false,false] && r.wakes == 0 && r.acquisitions.isEmpty && r.changes.isEmpty)
    p.toggle()
    precondition(!p.isEnabled && r.power.sleepDisabled == false && r.ids.isEmpty)
    p.finishLogging()
}
print("PASS: system-only session survives two 10-minute resets via preferences or heartbeat, no display, no new prompt")

// Virtual policy clock only. No system power setting is changed in this test.
// Deliberately give the model no other user activity or competing assertions.
for battery in [false,true] {
    for display in [false,true] {
        let r = Rig()
        r.helperState = .enabled
        r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:battery,batteryPercent:80)
        let p = r.controller(logURL:folder())
        let idleLimit = 5 * 60
        func idleSleepDue(at seconds: Int) -> Bool {
            seconds >= idleLimit && r.power.sleepDisabled == false && r.ids.isEmpty
        }
        precondition(!idleSleepDue(at:299) && idleSleepDue(at:300))
        p.setMode(awake:true,display:display)
        p.refresh()
        let session = p.startedAt
        for second in 1...660 {
            r.advance(1)
            if second == 299 { r.ids = r.ids.filter { $0.value } } // lost system assertion
            if second == 300 {
                r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:battery,batteryPercent:80)
                p.receive(.powerPreferences)
                precondition(r.ids.values.contains(false) && !idleSleepDue(at:second))
            }
            p.refresh()
            precondition(p.startedAt == session && p.isEnabled && p.sleepDisabled == true)
            precondition(!idleSleepDue(at:second) && r.ids.values.contains(false))
            precondition(r.ids.values.contains(true) == display && p.displayActive == display)
        }
        precondition(r.registrations == [true,false] && r.wakes == (display ? 1:0))
        p.setMode(awake:false,display:false)
        precondition(!p.isEnabled && !r.pending && r.ids.isEmpty && r.power.sleepDisabled == false)
        precondition(!idleSleepDue(at:299) && idleSleepDue(at:300))
        p.finishLogging()
    }
}
print("PASS: simulated 5-minute idle policy on AC/battery with and without display, 660 ticks each, assertion loss at 299, drift at 300 and original restored")

for display in [false,true] {
    let r = Rig()
    r.helperState = .enabled
    let p = r.controller(logURL:folder())
    p.setMode(awake:true,display:display)
    p.refresh()
    r.delayedStop = true
    r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:false,batteryPercent:50)
    p.receive(.powerPreferences)
    precondition(p.repairingPower && p.isEnabled)
    p.keepDisplayOn = !display
    r.delayedStop = false
    r.requestStop()
    p.refresh()
    precondition(p.isEnabled && p.sleepDisabled == true && p.displayActive == !display)
    precondition(r.ids.values.contains(true) == !display && r.ids.values.contains(false))
    p.stop { precondition($0) }
    precondition(r.ids.isEmpty && !r.running && !r.pending)
    p.finishLogging()
}
print("PASS: changing display preference during verified power repair preserves independent switches")

// An idle timeout can lock the screen. Retain an already verified app
// assertion, without starting an authorized session or waking a locked screen.
for ending in ["unlock","stop","revoke","low","thermal","switchUser","loseOwner","loseAssertion","resetElsewhere"] {
    let r = Rig()
    r.helperState = .enabled
    let p = r.controller(logURL:folder())
    p.toggle()
    p.refresh()
    let token = r.ids, start = p.startedAt
    r.advance(300)
    r.isLocked = true
    p.receive(.lock(true))
    p.receive(.screen(true))
    r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:false,batteryPercent:60)
    p.receive(.powerPreferences)
    for _ in 0..<305 {
        r.advance(1)
        p.refresh()
        precondition(p.isEnabled && p.locked && !p.repairingPower && r.ids == token, "existing idle assertion was lost during screen lock")
        precondition(r.starts == 1 && r.wakes == 0 && r.changes.isEmpty && r.power.sleepDisabled == false)
    }
    switch ending {
    case "unlock":
        r.isLocked = false
        p.receive(.lock(false))
        p.refresh()
        precondition(p.isEnabled && p.startedAt == start && r.ids == token && p.sleepDisabled == true)
        precondition(r.registrations == [true,false])
    case "stop": p.stop { precondition($0) }
    case "revoke": r.helperState = .needsApproval
    case "low": r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:true,batteryPercent:8)
    case "thermal": r.thermal = .serious
    case "switchUser": p.receive(.active(false))
    case "loseOwner": r.ownsActiveSession = false
    case "loseAssertion": r.ids.removeAll()
    default:
        r.power = .init(sleepDisabled:true,lidClosed:false,onBattery:false,batteryPercent:50)
        p.refresh()
        r.isLocked = false
        p.receive(.lock(false))
        precondition(p.isEnabled && r.starts == 1 && r.ids == token)
    }
    p.refresh()
    if !["unlock","resetElsewhere"].contains(ending) {
        precondition(!p.isEnabled && r.ids.isEmpty && r.starts == 1 && !r.running)
    }
    precondition(r.wakes == 0 && !p.displayActive && r.acquisitions.isEmpty)
    p.stop { precondition($0) }
    p.finishLogging()
}
print("PASS: existing idle assertion while locked, no new privilege or wake, 9 unlock and safety paths")

do {
    let r = Rig()
    let p = r.controller(logURL: folder())
    precondition(p.lowBatteryThreshold == 10 && !p.keepDisplayOn && !p.displayActive && !p.isEnabled)
    p.keepDisplayOn = true
    precondition(p.keepDisplayOn && p.displayActive && !p.isEnabled && r.starts == 0 && r.wakes == 1)
    precondition(r.ids.count == 1 && r.ids.values.first == true)
    p.toggle()
    p.refresh()
    precondition(p.isEnabled && p.displayActive && r.ids.count == 2 && r.starts == 1)
    p.receive(.lock(true))
    precondition(p.locked && p.isEnabled && p.keepDisplayOn && !p.displayActive && r.ids.count == 1)
    r.power = PowerSnapshot(sleepDisabled: true, lidClosed: true, onBattery: false, batteryPercent: 48)
    r.panel = PanelSnapshot(onlineBuiltIn: nil, onlineExternal: true, hasAwakeBuiltIn: false)
    p.receive(.screen(true))
    precondition(r.changes.isEmpty && p.screenAsleep == true)
    r.isLocked = true
    p.receive(.lock(false))
    precondition(p.locked && r.changes.isEmpty)
    r.isLocked = false
    p.refresh()
    precondition(p.displayActive && r.wakes == 1 && r.changes == [true])
    p.receive(.screen(false))
    r.advance(0.3)
    r.panel = PanelSnapshot(onlineBuiltIn: 42, onlineExternal: true, hasAwakeBuiltIn: true)
    p.refresh()
    precondition(p.log.recent.first?.kind == "recovered" && p.log.recent.first?.duration == 0.3)
    p.toggle()
    precondition(!p.isEnabled && p.displayActive && p.keepDisplayOn && p.sleepDisabled == false)
    precondition(r.changes == [true, false] && r.ids.count == 1)
    p.setMode(awake: true, display: false)
    p.refresh()
    precondition(p.isEnabled && !p.displayActive && !p.keepDisplayOn && r.ids.values.first == false)
    p.setMode(awake: false, display: false)
    precondition(!p.isEnabled && !p.displayActive && r.ids.isEmpty && !r.running)
    p.keepDisplayOn = true
    p.stop { precondition($0) }
    precondition(!p.keepDisplayOn && !p.displayActive && r.ids.isEmpty)
    p.finishLogging()
    print("PASS: independent four modes, lock, readback, unlock without user activity, app exit")
}
do {
    let r = Rig()
    r.power = PowerSnapshot(sleepDisabled: true, lidClosed: false, onBattery: true, batteryPercent: 38)
    let p = r.controller(logURL: folder())
    p.lowBatteryThreshold = 37
    p.setMode(awake: true, display: true)
    p.refresh()
    precondition(p.isEnabled && p.displayActive && p.expectedOriginal == true)
    p.lowBatteryThreshold = 38
    precondition(!p.keepDisplayOn && !p.isEnabled && r.ids.isEmpty && r.power.sleepDisabled == true)
    let starts = r.starts
    p.toggle()
    precondition(p.phase == .failed && r.starts == starts)
    p.lowBatteryThreshold = 5
    p.toggle()
    p.refresh()
    precondition(p.isEnabled)
    r.thermal = .serious
    p.receive(.thermal)
    precondition(!p.isEnabled && r.ids.isEmpty)
    r.thermal = .nominal
    p.refresh()
    precondition(!p.isEnabled && !r.running)
    p.keepDisplayOn = true
    r.thermal = .critical
    p.receive(.thermal)
    precondition(!p.keepDisplayOn && r.ids.isEmpty)
    p.finishLogging()
    print("PASS: battery threshold, prior system value true, thermal shutdown and no restart")
}
do {
    let r = Rig()
    let p = r.controller(logURL: folder())
    p.setMode(awake: true, display: true)
    p.refresh()
    precondition(p.isEnabled && p.displayActive)
    r.denyDisplay = true
    r.ids.removeAll()
    p.refresh()
    precondition(!p.displayActive && p.keepDisplayOn && p.isEnabled)
    let count = p.log.recent.count
    for _ in 0...50 { p.refresh() }
    precondition(p.log.recent.count == count)
    r.denyDisplay = false
    r.advance(3)
    p.refresh()
    precondition(p.displayActive && r.wakes == 1)
    r.expire = true
    p.refresh()
    precondition(!p.isEnabled && p.sleepDisabled == false)
    p.stop { precondition($0) }
    p.finishLogging()
    print("PASS: assertion readback, display failure isolation, lost lease and bounded retries")
}
do {
    let r = Rig()
    r.pending = true
    r.original = false
    r.power = PowerSnapshot(sleepDisabled: true, lidClosed: true, onBattery: true, batteryPercent: 20)
    let p = r.controller(logURL: folder())
    precondition(p.phase == .recoveryRequired)
    p.toggle()
    precondition(p.phase == .off && p.sleepDisabled == false && !p.keepDisplayOn)
    p.toggle()
    p.refresh()
    r.delayedStop = true
    var callbacks = 0
    p.stop { ok in precondition(!ok); callbacks += 1 }
    p.stop { ok in precondition(!ok); callbacks += 1 }
    precondition(p.phase == .stopping && callbacks == 0)
    r.delayedStop = false
    r.confirmationFails = true
    r.requestStop()
    precondition(callbacks == 2 && p.phase == .failed)
    p.finishLogging()
    print("PASS: pending recovery, exit callbacks and mismatched system readback")
}
do {
    let root = folder()
    let r = Rig()
    let p = r.controller(logURL: root)
    r.advance(1)
    p.receive(.network("Wi-Fi 路径可用"))
    p.receive(.signal(-61))
    r.advance(29)
    p.updateMetrics(cpu: 55.1, gpu: 45.7, rpm: [1750, 1800], targets: [1700, 1800])
    p.refresh()
    r.advance(1)
    p.receive(.sleep)
    r.advance(180)
    p.receive(.wake)
    let rows = p.log.entries(from: .distantPast, to: .distantFuture)
    precondition(rows.contains { $0.kind == "sample" && $0.cpu == 55.1 && $0.wifiRSSI == -61 && $0.targets.count == 2 })
    precondition(rows.contains { $0.kind == "gap" && $0.gapStart != nil && $0.cpu == nil })
    precondition(rows.contains { $0.kind == "sleep" } && rows.contains { $0.kind == "wake" })
    precondition(rows[0].date >= rows[1].date && !p.log.writeFailed)
    r.advance(1)
    p.finishLogging()
    let clean = ActivityLog(directory: root, clock: { r.now })
    precondition(clean.previous?.title == "应用已退出" && !clean.recent.isEmpty)
    clean.finish()
    r.advance(92 * 86400)
    let pruned = ActivityLog(directory: root, clock: { r.now })
    precondition(pruned.recent.isEmpty && pruned.previous == nil && pruned.entries(from: .distantPast, to: .distantFuture).isEmpty)
    print("PASS: sampled sensors, sleep/wake gap, local history, clean exit and 90-day retention")
}
do {
    let r = Rig()
    let root = folder()
    let p = r.controller(logURL: root, diagnostics: true)
    p.toggle()
    p.keepDisplayOn = true
    p.setMode(awake: true, display: true)
    p.finishLogging()
    precondition(!FileManager.default.fileExists(atPath: root.path) && r.starts == 0 && r.wakes == 0 && r.ids.isEmpty)
    print("PASS: diagnostic previews cannot write power state or create a log")
}

do {
    let r = Rig()
    let p = r.controller(logURL: folder())
    p.startAutomatically()
    precondition(r.starts == 0 && p.phase == .off && !p.canUninstallHelper)
    p.uninstallHelper { precondition(!$0) }
    p.finishLogging()
    for restored in [true, false] {
        let rig = Rig()
        rig.pending = true
        rig.original = false
        let controller = rig.controller(logURL: folder())
        precondition(controller.phase == .recoveryRequired)
        rig.pending = false // background recovery raced the visible Recover button
        rig.power = PowerSnapshot(sleepDisabled: !restored, lidClosed: false, onBattery: false, batteryPercent: 50)
        controller.toggle()
        precondition(controller.phase == (restored ? .off : .failed) && rig.starts == 0 && !controller.isEnabled)
        controller.finishLogging()
    }
    print("PASS: no unattended authorization, recovery button verifies background restore without re-enabling")
}

do {
    let r = Rig()
    let p = r.controller(logURL:folder())
    p.keepDisplayOn = true
    precondition(r.acquisitions.isEmpty)
    p.toggle(); p.refresh()
    precondition(p.panelHoldActive && r.acquisitions == [42])
    for _ in 0..<70 { r.advance(1); p.refresh() }
    precondition(r.acquisitions == [42] && r.releases == 0)
    r.power = .init(sleepDisabled:true,lidClosed:true,onBattery:false,batteryPercent:52)
    r.panel = .init(onlineBuiltIn:nil,onlineExternal:true,hasAwakeBuiltIn:false)
    p.refresh()
    precondition(p.panelHoldActive && r.releases == 0 && r.changes == [true])
    p.receive(.lock(true))
    precondition(!p.panelHoldActive && r.releases == 1)
    p.receive(.lock(false))
    precondition(!p.panelHoldActive && r.acquisitions == [42])
    r.power = .init(sleepDisabled:true,lidClosed:false,onBattery:false,batteryPercent:50)
    r.panel = .init(onlineBuiltIn:42,onlineExternal:false,hasAwakeBuiltIn:true)
    p.refresh()
    precondition(!p.panelHoldActive && r.acquisitions == [42] && p.displayActive && p.isEnabled)
    precondition(p.closedDisplayStatus == "仅内屏 · 已请求常亮" && r.ids.count == 2)
    r.panel = .init(onlineBuiltIn:42,onlineExternal:true,hasAwakeBuiltIn:true)
    p.refresh()
    precondition(p.panelHoldActive && r.acquisitions.count == 2)
    p.receive(.sleep)
    precondition(!p.panelHoldActive && r.releases == 2)
    p.receive(.wake)
    precondition(p.panelHoldActive && r.acquisitions.count == 3)
    p.keepDisplayOn = false
    precondition(!p.panelHoldActive && r.releases == 3 && p.isEnabled)
    p.keepDisplayOn = true
    r.thermal = .serious
    p.receive(.thermal)
    precondition(!p.panelHoldActive && r.releases == 4 && !p.isEnabled)
    p.finishLogging()
    print("PASS: per-panel hold before close, single acquisition, offline gap, lock, sleep, solo, thermal and switch release")
}
do {
    let r = Rig()
    r.helperState = .enabled
    let p = r.controller(logURL:folder())
    p.setMode(awake:true,display:true)
    p.refresh()
    let started = p.startedAt
    func drift() {
        r.advance(1)
        r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:false,batteryPercent:48)
        p.refresh()
    }
    drift()
    precondition(p.repairingPower && r.registrations == [true,false] && r.starts == 2)
    p.refresh()
    precondition(p.isEnabled && !p.repairingPower && p.startedAt == started && p.sleepDisabled == true)
    precondition(r.releases == 0 && p.panelHoldActive)
    r.advance(601)
    drift()
    p.refresh()
    precondition(p.isEnabled && r.starts == 3 && p.sleepDisabled == true)
    drift()
    precondition(!p.isEnabled && !p.repairingPower && r.starts == 3)
    precondition(r.registrations == [true,false,false] && r.ids.count == 1 && r.releases == 1)
    p.stop { precondition($0) }; p.finishLogging()
    print("PASS: verified recovery of an externally cleared request without authorization, preserved session, rapid conflicts stop")
}
for scenario in 0...5 {
    let r = Rig()
    r.helperState = .enabled
    let p = r.controller(logURL:folder())
    p.setMode(awake:true,display:true)
    p.refresh()
    r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:false,batteryPercent:48)
    r.delayedStop = true
    p.refresh()
    precondition(p.repairingPower)
    switch scenario {
    case 0: p.stop { precondition($0) }
    case 1: p.receive(.lock(true))
    case 2: p.receive(.sleep)
    case 3: r.helperState = .needsApproval
    case 4: r.thermal = .critical; p.receive(.thermal)
    default: r.advance(8)
    }
    r.delayedStop = false
    r.requestStop()
    precondition(r.starts == 1 && !p.repairingPower && !p.isEnabled && !p.panelHoldActive && !r.running)
    p.stop { precondition($0) }; p.finishLogging()
}
print("PASS: no automatic re-enable on quit, lock, sleep, revocation, overheating or stale reply")

do {
    let rig = Rig()
    let app = rig.controller(logURL:folder())
    let original = rig.panel
    app.setMode(awake:true,display:true)
    app.refresh()
    rig.advance(1)
    rig.power = .init(sleepDisabled:true,lidClosed:true,onBattery:false,batteryPercent:50)
    for _ in 0..<10 { app.refresh() }
    precondition(rig.changes.isEmpty, "do not race a healthy display at the lid edge")
    rig.advance(0.021)
    rig.panel = .init(onlineBuiltIn:nil,onlineExternal:true,hasAwakeBuiltIn:false)
    app.refresh()
    rig.advance(0.047)
    rig.panel = original
    app.refresh()
    precondition(rig.changes == [true])
    let stream = app.log.recent
    precondition(stream.filter { $0.kind == "lid" && $0.lidClosed == true }.count == 1)
    precondition(stream.contains { $0.title == "内屏已离线" && $0.issue && $0.panelOnline == false })
    precondition(stream.contains { $0.kind == "recovered" && abs(($0.duration ?? 0) - 0.047) < 0.00001 })
    rig.power = .init(sleepDisabled:true,lidClosed:false,onBattery:false,batteryPercent:50)
    app.refresh()
    rig.isLocked = true
    rig.power = .init(sleepDisabled:true,lidClosed:true,onBattery:false,batteryPercent:50)
    rig.panel = .init(onlineBuiltIn:nil,onlineExternal:true,hasAwakeBuiltIn:false)
    app.refresh()
    precondition(rig.changes == [true] && !app.displayActive && !app.panelHoldActive, "locked closure must not send")
    app.stop { precondition($0) }
    app.finishLogging()
    print("PASS: no speculative on transaction, immediate recovery on disconnect, 47 ms recorded, lock rejects requests")
}

// Match the original keep-awake + idle display policy on a standalone Mac.
// This is a deterministic state test. No panel brightness is simulated or asserted.
for battery in [false,true] {
    for displayFirst in [false,true] {
        let rig = Rig()
        rig.panel = .init(onlineBuiltIn:42,onlineExternal:false,hasAwakeBuiltIn:true)
        rig.power = .init(sleepDisabled:false,lidClosed:false,onBattery:battery,batteryPercent:70)
        let app = rig.controller(logURL:folder())
        if displayFirst {
            app.keepDisplayOn = true
            app.toggle()
        } else {
            app.toggle()
            app.refresh()
            app.keepDisplayOn = true
        }
        app.refresh()
        precondition(app.closedDisplayStatus == "仅内屏 · 已请求常亮")
        let original = rig.ids
        precondition(original.count == 2 && Set(original.values) == [true,false])
        rig.power = .init(sleepDisabled:true,lidClosed:true,onBattery:battery,batteryPercent:70)
        for _ in 0..<960 {
            rig.advance(30)
            app.refresh()
            precondition(app.isEnabled && app.displayActive && app.sleepDisabled == true)
            precondition(rig.changes.isEmpty && rig.ids == original && rig.acquisitions.isEmpty)
        }
        precondition(rig.starts == 1 && rig.wakes == 1)
        rig.power = .init(sleepDisabled:true,lidClosed:false,onBattery:battery,batteryPercent:70)
        app.refresh()
        // A cable can be inserted or removed without touching either switch.
        for i in 1...3 {
            rig.panel = .init(onlineBuiltIn:42,onlineExternal:true,hasAwakeBuiltIn:true)
            app.refresh()
            precondition(rig.acquisitions.count == i && app.panelHoldActive)
            precondition(app.closedDisplayStatus == "已提前请求")
            rig.panel = .init(onlineBuiltIn:42,onlineExternal:false,hasAwakeBuiltIn:true)
            app.refresh()
            precondition(!app.panelHoldActive && rig.releases == i)
            precondition(rig.ids == original && rig.changes.isEmpty && rig.wakes == 1)
        }
        app.keepDisplayOn = false
        precondition(!app.displayActive && app.isEnabled && rig.ids.count == 1)
        app.stop { precondition($0) }
        precondition(rig.ids.isEmpty && rig.power.sleepDisabled == false)
        app.finishLogging()
    }
}
print("PASS: v1 solo policy, 4 simulated 8h sessions on AC/battery with both switch orders, 12 monitor attach/detach cycles, no extra wake or display transaction")

// Check the display-first event order. A lid signal can precede or follow the
// display disappearing. No event should wait on a helper renewal or trigger
// a second transaction just because other notifications arrive in a burst.
for order in ["lid-first", "offline-first", "together"] {
    let r = Rig()
    let app = r.controller(logURL:folder())
    app.setMode(awake:true,display:true)
    app.refresh()
    let active = r.panel
    let gone = PanelSnapshot(onlineBuiltIn:nil,onlineExternal:true,hasAwakeBuiltIn:false)
    var steps = [String]()
    r.reportStep = { steps.append($0) }
    if order == "lid-first" {
        r.power = .init(sleepDisabled:true,lidClosed:true,onBattery:false,batteryPercent:50)
        app.panelChanged()
        precondition(!steps.contains("connect") && !steps.contains("heartbeat"))
        r.advance(0.231)
    } else if order == "offline-first" {
        r.panel = gone
        app.panelChanged()
        precondition(!steps.contains("connect"))
        r.advance(0.015)
    }
    r.power = .init(sleepDisabled:true,lidClosed:true,onBattery:false,batteryPercent:50)
    r.panel = gone
    steps.removeAll()
    app.panelChanged()
    precondition(steps == ["panel","thermal","lock","assertion","assertion","connect"], "unexpected order \(steps)")
    precondition(r.changes == [true] && r.wakes == 1)
    steps.removeAll()
    for _ in 1...32 { r.advance(0.003); app.panelChanged() }
    precondition(!steps.contains("heartbeat") && r.changes == [true])
    r.panel = active
    r.advance(0.12)
    app.panelChanged()
    precondition(app.log.recent.filter { $0.kind == "recovered" }.count == 1)
    app.refresh()
    precondition(steps.contains("heartbeat") && r.changes == [true])
    r.power = .init(sleepDisabled:true,lidClosed:false,onBattery:false,batteryPercent:50)
    app.panelChanged()
    app.stop { precondition($0) }
    app.finishLogging()
    steps.removeAll()
    app.panelChanged()
    precondition(steps.isEmpty && r.changes == [true] && r.ids.isEmpty)
}
print("PASS: display-first order, 3 event sequences and 96 duplicate signals. No duplicate write or extra helper renewal, ordinary heartbeat intact.")

for reason in ["locked","inactive","sleep","critical","low","lost","disabled","no-displays","unknown-lid","no-owner","display-denied","wrong-panel"] {
    let r = Rig()
    let app = r.controller(logURL:folder())
    app.setMode(awake:true,display:true)
    app.refresh()
    var lid:Bool? = true
    if reason == "inactive" { app.receive(.active(false)) }
    if reason == "sleep" { app.receive(.sleep) }
    if reason == "disabled" { app.keepDisplayOn = false }
    if reason == "unknown-lid" { lid = nil }
    if reason == "display-denied" {
        r.ids = r.ids.filter { !$0.value }
        r.denyDisplay = true
    }
    if reason == "locked" { r.isLocked = true }
    if reason == "no-owner" { r.ownsActiveSession = false }
    if reason == "critical" { r.thermal = .critical }
    r.power = .init(sleepDisabled:reason != "lost",lidClosed:lid,onBattery:true,batteryPercent:reason == "low" ? 5:50)
    r.panel = .init(onlineBuiltIn:reason == "wrong-panel" ? 56:nil,onlineExternal:reason != "no-displays",hasAwakeBuiltIn:false)
    app.panelChanged()
    precondition(r.changes.isEmpty, "unsafe display change \(reason)")
    if reason == "critical" || reason == "low" { precondition(!app.isEnabled && !app.keepDisplayOn && r.ids.isEmpty) }
    app.stop { precondition($0) }
    app.finishLogging()
}
print("PASS: 12 unsafe/cancelled configurations never reconnect on the panel event path.")

// Preference notifications are hints. Validate the current registry setting
// and all existing guards. Our own repair also generates notifications.
do {
    let r = Rig()
    r.helperState = .enabled
    let app = r.controller(logURL:folder())
    app.receive(.powerPreferences)
    precondition(r.starts == 0 && r.changes.isEmpty)
    app.setMode(awake:true,display:true)
    app.refresh()
    let start = app.startedAt
    var steps: [String] = []
    r.reportStep = { steps.append($0) }
    for _ in 0..<30 { app.receive(.powerPreferences) }
    precondition(r.starts == 1 && steps.isEmpty && app.startedAt == start)
    r.power = .init(sleepDisabled:nil,lidClosed:false,onBattery:false,batteryPercent:50)
    app.receive(.powerPreferences)
    precondition(r.starts == 1 && steps.isEmpty)
    r.power = .init(sleepDisabled:false,lidClosed:false,onBattery:false,batteryPercent:50)
    app.receive(.powerPreferences)
    precondition(app.repairingPower && r.registrations == [true,false])
    for _ in 0..<30 { app.receive(.powerPreferences) }
    precondition(r.starts == 2)
    app.refresh()
    precondition(app.startedAt == start && !app.repairingPower && app.sleepDisabled == true)
    precondition(r.wakes == 1 && r.acquisitions.count == 1 && r.changes.isEmpty)
    app.stop { precondition($0) }
    app.receive(.powerPreferences)
    precondition(r.ids.isEmpty && r.starts == 2 && r.power.sleepDisabled == false)
    app.finishLogging()
    print("PASS: preference hints cannot enable an inactive session. One verified repair across 60 duplicate notices, no new prompt or display writes.")
}

for situation in ["reopened","low","still-closed"] {
    let r = Rig()
    let app = r.controller(logURL:folder())
    app.setMode(awake:true,display:true)
    app.refresh()
    r.power = .init(sleepDisabled:true,lidClosed:true,onBattery:false,batteryPercent:80)
    r.panel = .init(onlineBuiltIn:nil,onlineExternal:true,hasAwakeBuiltIn:false)
    let edge = r.now
    var delayed = false
    r.reportStep = { s in
        if s == "panel", !delayed {
            delayed = true
            r.advance(0.26)
            if situation == "reopened" {
                r.power = .init(sleepDisabled:true,lidClosed:false,onBattery:false,batteryPercent:80)
            } else if situation == "low" {
                r.power = .init(sleepDisabled:true,lidClosed:true,onBattery:true,batteryPercent:3)
            }
        }
    }
    app.panelChanged()
    r.reportStep = nil
    precondition(delayed)
    if situation == "still-closed" {
        precondition(r.changes == [true])
        precondition(app.log.recent.first(where: { $0.kind == "lid" })?.date == edge)
    } else {
        precondition(r.changes.isEmpty)
        if situation == "low" { precondition(!app.isEnabled && !app.displayActive) }
    }
    app.stop { precondition($0) }
    app.finishLogging()
}
print("PASS: a 260 ms blocked panel read resamples protection and lid state, discards stale actions and retains the original close time.")

// Exercise upgrade from either prior preference without writing any real defaults.
final class MemorySettings: UserDefaults {
    private var values = [String:Bool]()
    override func bool(forKey key: String) -> Bool { values[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func object(forKey key: String) -> Any? { values[key] }
}
for oldChoice: Bool? in [nil, false, true] {
    let preferences = MemorySettings()
    if let oldChoice { preferences.set(oldChoice, forKey:"KWClassicPanel") }
    for _ in 1...2 {
        let r = Rig()
        let app = r.controller(logURL: folder(), defaults: preferences)
        precondition(!app.isEnabled && !app.keepDisplayOn)
        app.setMode(awake:true,display:true)
        app.refresh()
        let initial = r.ids
        let active = r.panel
        precondition(r.acquisitions == [42] && app.panelHoldActive && r.changes.isEmpty)
        r.power = .init(sleepDisabled:true,lidClosed:true,onBattery:false,batteryPercent:50)
        app.panelChanged()
        precondition(r.changes.isEmpty && r.ids == initial)
        precondition(app.log.recent.first(where:{ $0.kind == "lid" })?.detail == "提前检测")
        r.advance(0.025)
        r.panel = .init(onlineBuiltIn:nil,onlineExternal:true,hasAwakeBuiltIn:false)
        app.panelChanged()
        for _ in 1...20 { r.advance(0.020); app.panelChanged() }
        precondition(r.changes == [true] && app.panelHoldActive && r.starts == 1)
        r.advance(0.045)
        r.panel = active
        app.panelChanged()
        precondition(app.log.recent.filter { $0.kind == "recovered" }.count == 1)
        r.power = .init(sleepDisabled:true,lidClosed:false,onBattery:false,batteryPercent:50)
        app.panelChanged()
        app.stop { precondition($0) }
        app.finishLogging()
        precondition(r.ids.isEmpty && r.power.sleepDisabled == false && r.changes == [true])
        precondition(r.releases == 1 && !app.panelHoldActive && r.acquisitions == [42])
    }
}
print("PASS: old preferences (missing, false, true) cannot alter the only detection path on launch or relaunch. Single hold, one reconnect, safe release.")
