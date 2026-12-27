import AppKit
import ServiceManagement

if CommandLine.arguments.contains("--diagnose") {
    let state = PowerSnapshot.read()
    print("干活不能停 2.0.0 Beta 10 — 只读诊断")
    print("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
    print("SleepDisabled: \(state.sleepDisabled.map { $0 ? "1" : "0" } ?? "unknown")")
    print("Lid: \(state.lidClosed.map { $0 ? "closed" : "open" } ?? "unknown")")
    print("Power: \(state.onBattery ? "battery" : "AC")")
    print("Battery: \(state.batteryPercent.map(String.init) ?? "unknown")")
    print("Recovery record: \(FileManager.default.fileExists(atPath: "/Library/Application Support/local.ari.LidStay") ? "present" : "none")")
    let panel = PanelDriver.snapshot()
    print("Panel control API: \(PanelDriver.canConfigure)")
    print("Panel hold compatible: \(PanelProtection.supported)")
    print("Built-in display ID: \(panel?.onlineBuiltIn.map(String.init) ?? "unavailable")")
    print("Built-in display awake (reported): \(panel.map { String($0.hasAwakeBuiltIn) } ?? "unknown")")
    print("External display available: \(panel.map { String($0.onlineExternal) } ?? "unknown")")
    let reading = CoolingReader().read()
    print("Fans: \(reading.speeds) RPM, targets: \(reading.targets), limits: \(reading.limits)")
    print("CPU: \(reading.cpu.map { String($0) } ?? "—") GPU: \(reading.gpu.map { String($0) } ?? "—")")
    print("Fan modes: \(reading.modes), global: \(reading.testMode.map(String.init) ?? "—")")
    #if SHARED_CONTROL
    let shared = SharedControl.shared
    var helperMatches = false
    if case .verified(let team) = PowerBridge.identity(PowerBridge.client),
       let requirement = PowerBridge.requirement(PowerBridge.daemon,team:team) {
        helperMatches = PowerRegistration.verifiedHelper(requirement)
    }
    print("Signed app and helper match: \(helperMatches), manifest: \(SharedControl.validManifest()), installed: \(SharedControl.installed)")
    if helperMatches && SharedControl.installed {
        print("System registration status: \(SMAppService.daemon(plistName:PowerBridge.plist).status.rawValue)")
    }
    print("Shared service: \(shared.status), \(PowerBridge.daemon)")
    print("Guarded fan control eligible: \(CoolingCapability.eligible(reading))")
    print("Fans in system mode: \(reading.free), fresh sensors: \(reading.ready(at:Date(),guardedSession:true))")
    print("Fan recovery pending: \(FileManager.default.fileExists(atPath:CoolingWire.pending))")
    #else
    print("Signed fan qualification: \(CoolingCapability.approved(reading.limits))")
    print("Local fan trial eligible: \(LocalCoolingBuild.available && CoolingCapability.eligible(reading) && reading.free && reading.ready(at:Date(),guardedSession:true))")
    #if LOCAL_COOLING
    print("Fan helper intact: \(AuthorizedCoolingSession.intact()), app identity: \(CoolingWire.hostHash(pid:getpid()) != nil)")
    print("Local fan recovery pending: \(FileManager.default.fileExists(atPath:CoolingWire.pending))")
    #endif
    #endif
    print("Power helper route: \(PowerRegistration.configured().helperState.key)")
    print("System thermal state: \(ProcessInfo.processInfo.thermalState.rawValue)")
    print("Localized entries: \(Language.dictionary.count)")
    exit(0)
}

#if SHARED_CONTROL
// An update can leave the previous signed helper resident even after the
// application bundle has been replaced. Never interrupt a lease or a recovery.
private func refreshControlIfIdle() -> Bool {
    guard SharedControl.shared.status == .enabled,
          !PowerRecord().pending, !FileManager.default.fileExists(atPath:CoolingWire.pending),
          NSRunningApplication.runningApplications(withBundleIdentifier:PowerBridge.client)
            .allSatisfy({ $0.processIdentifier == getpid() }) else { return false }
    var refreshed: Bool?
    SharedControl.shared.refreshInstalledHelper { refreshed = $0 }
    let deadline = ProcessInfo.processInfo.systemUptime + 30
    while refreshed == nil && ProcessInfo.processInfo.systemUptime < deadline {
        RunLoop.main.run(until:Date().addingTimeInterval(0.05))
    }
    return refreshed == true
}
if CommandLine.arguments == [CommandLine.arguments[0], "--refresh-control"] {
    let refreshed = refreshControlIfIdle()
    print("Helper ready",refreshed,"system registration",SharedControl.shared.status)
    exit(refreshed ? 0:3)
}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--probe-control" {
    exit(SharedCheck.probe() ? 0:3)
}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--verify-shared" {
    exit(SharedCheck.verify() ? 0:3)
}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--verify-continuity" {
    exit(SharedCheck.continuity() ? 0:3)
}
#endif

#if LOCAL_COOLING || SHARED_CONTROL
// Explicit, one-shot bench command. This does not enter NSApplication or set
// startup preferences. It uses the very same authorization, test and automatic
// release paths as the Test Fans button. No RPM or SMC key can be supplied.
if CommandLine.arguments.count == 2 && ["--check-fans","--verify-full","--verify-profiles"].contains(CommandLine.arguments[1]) {
    guard getuid() != 0, NSRunningApplication.runningApplications(withBundleIdentifier:CoolingBridge.client)
        .allSatisfy({ $0.processIdentifier == getpid() }) else {
        print("A copy is already running. Use the Test Fans button.")
        exit(2)
    }
    #if SHARED_CONTROL
    guard SharedControl.shared.status == .enabled else { print("Approve the shared helper in Settings first."); exit(2) }
    #endif
    let profiles = CommandLine.arguments[1] == "--verify-profiles"
    let verifyFull = profiles || CommandLine.arguments[1] == "--verify-full"
    var phase:CoolingMode = profiles ? .fixed:.full
    let fixedPair = [3000,3300]
    let suite = "local.ari.LidStay.Check."+UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    let controller = CoolingController(defaults:defaults,allowEnrollment:false)
    let monitor = CoolingReader()
    let started = ProcessInfo.processInfo.systemUptime
    var outcome:String?
    var requested = false
    var lastStatus = ""
    var firstManual:TimeInterval?
    var tracked = 0
    controller.onEvent = { message,issue in
        print("Event",message)
        if issue || !verifyFull || message == tr(CoolingReply.cancelled.key) { outcome=message }
    }
    while ProcessInfo.processInfo.systemUptime-started<110 && outcome == nil {
        RunLoop.main.run(until:Date().addingTimeInterval(0.2))
        if !requested, controller.canTest {
            print("Before",controller.speeds,controller.targets,controller.sample.modes)
            if profiles {
                var profile = controller.preset(1)
                profile.mode = .fixed
                profile.linked = false
                profile.fixed = fixedPair
                controller.apply(profile)
            } else if verifyFull { controller.fullSpeed() } else { controller.testFans() }
            requested = true
        }
        let sample = monitor.read()
        let line = "\(controller.status)  RPM=\(sample.speeds) target=\(sample.targets) modes=\(sample.modes) handoff=\(sample.testMode ?? -1)"
        if line != lastStatus { print(line); fflush(stdout); lastStatus=line }
        let now = ProcessInfo.processInfo.systemUptime
        if !sample.free, firstManual == nil { firstManual=now }
        if let firstManual, now-firstManual>55 { break }
        if !requested && now-started>6 { break }
        guard verifyFull, controller.mode == phase, sample.modes == [1,1],
              (sample.testMode == 0 || (sample.testMode == 1 && FileManager.default.fileExists(atPath:CoolingWire.pending))),
              sample.targets.count == 2, sample.speeds.count == 2,
              zip(sample.speeds,sample.targets).allSatisfy({abs($0-$1)<=150}) else {
            tracked=0
            continue
        }
        let targetsMatch:Bool
        switch phase {
        case .fixed: targetsMatch = sample.targets == fixedPair
        case .curve: targetsMatch = sample.targets[0]==sample.targets[1] && (3750...4900).contains(sample.targets[0])
        case .full: targetsMatch = sample.targets == [5777,5777]
        case .automatic: targetsMatch = false
        }
        tracked = targetsMatch ? tracked+1:0
        if tracked >= 3 {
            print("Confirmed",phase.rawValue,"measured",sample.speeds,"requested",sample.targets)
            tracked = 0
            if phase == .fixed {
                var profile = controller.preset(1)
                profile.curves[0] = CoolingCurve(points:[
                    CoolingPoint(temperature:40,rpm:3750,kind:.bezier,right:CGPoint(x:53,y:3800)),
                    CoolingPoint(temperature:75,rpm:4200,kind:.bezier,left:CGPoint(x:69,y:4010),right:CGPoint(x:82,y:4410)),
                    CoolingPoint(temperature:95,rpm:4900)])
                phase = .curve
                controller.apply(profile)
            } else if phase == .curve {
                phase = .full
                controller.fullSpeed()
            } else { outcome=tr(CoolingReply.tracking.key) }
        }
    }
    var restored:Bool?
    controller.prepareToQuit { restored=$0 }
    let end = ProcessInfo.processInfo.systemUptime
    while restored == nil && ProcessInfo.processInfo.systemUptime-end<5 {
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
    }
    controller.shutdown()
    defaults.removePersistentDomain(forName:suite)
    let after = monitor.read()
    print("After",after.speeds,after.targets,after.modes,after.testMode ?? -1)
    print("Result",outcome ?? "not available")
    let success = outcome == tr(verifyFull ? CoolingReply.tracking.key:CoolingReply.testPassed.key)
        && restored == true && after.free && !FileManager.default.fileExists(atPath:CoolingWire.pending)
    exit(success ? 0:3)
}
#endif

#if SHARED_CONTROL
if SharedControl.shared.status == .enabled {
    _ = refreshControlIfIdle()
}
#endif
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
