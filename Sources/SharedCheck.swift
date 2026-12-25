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
