#if SHARED_CONTROL
import AppKit

/// Bounded local diagnostics. No registration, no preferences from the app,
/// no command arguments sent to the daemon, and no change to panel policy.
enum SharedCheck {
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private static func step() { RunLoop.main.run(until:Date().addingTimeInterval(0.1)) }
    private static func safe() -> Bool {
        let s = PowerSnapshot.read()
        return !s.onBattery && s.powerSourceKnown && s.lidClosed == false &&
            ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue &&
            SharedControl.shared.status == .enabled
    }
    static func probe() -> Bool {
        guard SharedControl.shared.status == .enabled else { return false }
        let session = SharedCoolingSession()
        defer { session.invalidate() }
        var result:Bool?
        session.authorize { result = $0 == nil }
        let start = now
        while result == nil && now-start < 7 { step() }
        print("Signed XPC version \(PowerBridge.protocolVersion):",result == true ? "OK":"failed")
        return result == true
    }

    // A short burst won't catch the handback that can happen once the Mac
    // cools down. Exercise the actual UI controller using isolated defaults.
    // Observe independently of its own sampling and log any loss of control.
    static func continuity() -> Bool {
        guard getuid() != 0, NSRunningApplication.runningApplications(withBundleIdentifier:PowerBridge.client)
            .allSatisfy({ $0.processIdentifier == getpid() }), safe(),
              !FileManager.default.fileExists(atPath:CoolingWire.pending) else { return false }
        let suite = "local.ari.LidStay.Continuity."+UUID().uuidString
        guard let prefs = UserDefaults(suiteName:suite) else { return false }
        defer { prefs.removePersistentDomain(forName:suite) }
        let controller = CoolingController(defaults:prefs,allowEnrollment:false)
        defer { controller.shutdown() }
        let reader = CoolingReader()
        var failed = false
        controller.onEvent = { message,issue in
            print("Event",message)
            failed = failed || issue || message == tr(CoolingReply.resuming.key)
        }
        let connect = now
        while !controller.canTest && now-connect < 5 { step() }
        guard controller.canTest, controller.sample.free, safe() else { return false }
        print("Before",controller.speeds,controller.targets,controller.sample.modes)
        let start = now
        var previous = start, lastSafety = start
        var phase:CoolingMode = .full
        var confirmed:TimeInterval?
        var samples = 0, worstGap = 0.0, completed = false
        var hasControl = false
        controller.fullSpeed()
        while !failed && now-start < 345 {
            step()
            let s = reader.read(), t = now
            let gap = t-previous
            previous = t
            if t-lastSafety > 0.9 {
                guard safe() else { break }
                lastSafety = t
            }
            guard !failed, gap < 1, s.ready(at:Date(),guardedSession:true,allowHandoff:true),
                  s.fanCount == 2, controller.controlProgress != tr("正在测试") else { break }
            let manual = s.modes == [1,1] && s.testMode == 1
            let full = s.targets == [5777,5777]
            let live = manual && s.speeds.allSatisfy { $0 > 0 } && s.targets.allSatisfy { $0 >= 1350 }
            if controller.mode == phase && live && (phase == .curve || full) { hasControl = true }
            if hasControl && (!live || (phase == .full && !full)) {
                print("FAIL control lost",t-start,s.speeds,s.targets,s.modes,s.testMode ?? -1)
                break
            }
            let settled = zip(s.speeds,s.targets).allSatisfy { abs($0-$1) <= 150 }
            if confirmed == nil && hasControl && controller.mode == phase && settled {
                confirmed = t
                print("Confirmed",phase.rawValue,t-start,s.speeds,s.targets)
            }
            print(String(format:"%.3f",t-start),phase.rawValue,s.speeds,s.targets,s.modes,s.testMode ?? -1)
            fflush(stdout)
            guard let since = confirmed else { continue }
            worstGap = max(worstGap,gap)
            samples += 1
            if t-since >= 150 {
                print("Summary",phase.rawValue,t-since,"samples",samples,"maxGap",worstGap)
                if phase == .curve { completed = true; break }
                phase = .curve
                confirmed = nil
                samples = 0
                worstGap = 0
                var curve = controller.preset(4)
                curve.source = .average
                controller.apply(curve)
            }
        }
        var restored:Bool?
        controller.prepareToQuit { restored = $0 }
        let stop = now
        while restored == nil && now-stop < 7 { step() }
        let after = reader.read()
        let ok = completed && !failed && restored == true && after.free &&
            !FileManager.default.fileExists(atPath:CoolingWire.pending)
        print("After",after.speeds,after.modes,after.testMode ?? -1)
        print("Result",ok ? "PASS":"FAIL")
        return ok
    }
    static func verify() -> Bool {
        guard NSRunningApplication.runningApplications(withBundleIdentifier:PowerBridge.client)
            .allSatisfy({ $0.processIdentifier == getpid() }), safe(),
              PowerSnapshot.read().sleepDisabled == false, !PowerRecord().pending,
              !FileManager.default.fileExists(atPath:CoolingWire.pending) else {
            print("Requires approved helper, idle app, open lid, AC, normal automatic system settings.")
            return false
        }
        let suite = "local.ari.LidStay.Test."+UUID().uuidString
        guard let prefs = UserDefaults(suiteName:suite) else { return false }
        defer { prefs.removePersistentDomain(forName:suite) }
        let p = PowerRegistration.configured()
        let c = CoolingController(defaults:prefs,interactive:true,allowEnrollment:false)
        defer { c.shutdown() }
        let sensor = CoolingReader()
        var fanPass:Bool?
        var powerPass:Bool?
        c.onEvent = { text,error in
            print("Fan",text)
            if error || text == tr(CoolingReply.testPassed.key) { fanPass = !error }
        }
        var start = now
        while !c.canTest && now-start < 5 { step() }
        guard c.canTest, c.sample.free, safe() else { print(c.status); return false }
        let before = sensor.read()
        print("Initial RPM",before.speeds,"modes",before.modes)
        do {
            try p.start(recover:false,allowRegistration:false) { result in
                if case .finished = result { powerPass = true }
                else { print("Power failed",result); powerPass = false }
            }
        } catch { return false }
        start = now
        var lastBeat = now, began = false, observed = false, passed = false
        // Allow a stopped pair to spin up, respond and return to automatic.
        while now-start < 40 && powerPass == nil && safe() {
            step()
            guard p.ownsActiveSession, PowerSnapshot.read().sleepDisabled == true else { continue }
            if now-lastBeat > 0.8 {
                do { try p.heartbeat() } catch { break }
                lastBeat = now
            }
            if !began {
                print("Power confirmed 0 -> 1")
                began = true
                c.testFans()
            }
            let sample = sensor.read()
            if !observed, sample.modes == [1,1] {
                print("Fan targets",sample.targets,"modes",sample.modes)
                observed = true
            }
            if let fanPass {
                passed = observed && fanPass && sample.free && p.ownsActiveSession &&
                    PowerSnapshot.read().sleepDisabled == true
                print("Fan returned, power still active:",passed)
                break
            }
        }
        var restored:Bool?
        c.prepareToQuit { restored = $0 }
        try? p.requestStop()
        start = now
        while (restored == nil || powerPass == nil) && now-start < 10 { step() }
        let after = sensor.read()
        let automatic = after.free && !FileManager.default.fileExists(atPath:CoolingWire.pending)
        let original = PowerSnapshot.read().sleepDisabled == false && !p.pending
        print("Power restored",original,"fan modes",after.modes,"global",after.testMode ?? -1)
        return passed && restored == true && powerPass == true && automatic && original && safe()
    }
}
#endif
