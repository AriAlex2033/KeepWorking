import AppKit
import CoreWLAN
import Network
import notify

enum PowerEvent {
    case sleep, wake, screen(Bool), lock(Bool), active(Bool), thermal, powerPreferences
    case network(String), signal(Int?)
}

struct PowerEnvironment {
    var now: () -> Date = Date.init
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var power: () -> PowerSnapshot = PowerSnapshot.read
    var thermal: () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }
    var panel: () -> PanelSnapshot? = PanelDriver.snapshot
    var canConfigure: () -> Bool = { PanelDriver.canConfigure }
    var isLocked: () -> Bool = {
        guard let state = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return (state["CGSSessionScreenIsLocked"] as? Bool == true) ||
               (state[kCGSessionOnConsoleKey] as? Bool == false)
    }
}

/// Session and workspace events are evidence in their own right, never a
/// substitute for sampling the display topology after a transition.
final class PowerEvents {
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var signals: [DispatchSourceSignal] = []
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "local.ari.LidStay.network", qos: .utility)
    private let handle: (PowerEvent) -> Void
    private var signalSamplePending = false
    private var preferencesToken: Int32 = NOTIFY_TOKEN_INVALID
    private var preferencesPending = false

    init(handle: @escaping (PowerEvent) -> Void) {
        self.handle = handle
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: PowerEvent) {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in handle(event) }
            observers.append((center, observer))
        }
        observe(workspace, NSWorkspace.willSleepNotification, .sleep)
        observe(workspace, NSWorkspace.didWakeNotification, .wake)
        observe(workspace, NSWorkspace.screensDidSleepNotification, .screen(true))
        observe(workspace, NSWorkspace.screensDidWakeNotification, .screen(false))
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .active(false))
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification, .active(true))
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), .lock(true))
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked"), .lock(false))
        observe(.default, ProcessInfo.thermalStateDidChangeNotification, .thermal)
        // IOKit's kIOPMPrefsChangeNotify is an advisory hint only. Allow powerd
        // to publish the new registry state, coalescing a burst into one read.
        // The 1 s verification timer remains active on all system versions.
        let status = notify_register_dispatch("com.apple.system.powermanagement.prefschange",
                                              &preferencesToken, .main) { [weak self] _ in
            guard let self, !self.preferencesPending else { return }
            self.preferencesPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
                guard let self else { return }
                self.preferencesPending = false
                self.handle(.powerPreferences)
            }
        }
        if status != NOTIFY_STATUS_OK { preferencesToken = NOTIFY_TOKEN_INVALID }
        monitor.pathUpdateHandler = { path in
            let text: String
            if path.status != .satisfied { text = "无可用网络路径" }
            else if path.usesInterfaceType(.wifi) { text = "Wi-Fi 路径可用" }
            else if path.usesInterfaceType(.wiredEthernet) { text = "有线网络路径可用" }
            else { text = "网络路径可用" }
            DispatchQueue.main.async { handle(.network(text)) }
        }
        monitor.start(queue: queue)
        for value in [SIGTERM, SIGINT, SIGHUP] {
            signal(value, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: value, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
    }

    /// Read only signal level. Never collect an SSID, IP address, or BSSID.
    /// A valid local path or signal reading does not imply internet access.
    func sampleWiFi() {
        guard !signalSamplePending else { return }
        signalSamplePending = true
        queue.async { [weak self] in
            let value = CWWiFiClient.shared().interface()?.rssiValue()
            let reading = value.flatMap { (-125 ... -1).contains($0) ? $0 : nil }
            DispatchQueue.main.async { [weak self] in
                self?.signalSamplePending = false
                self?.handle(.signal(reading))
            }
        }
    }

    deinit {
        if preferencesToken != NOTIFY_TOKEN_INVALID { notify_cancel(preferencesToken) }
        for (center, observer) in observers { center.removeObserver(observer) }
        for source in signals { source.cancel() }
        monitor.cancel()
    }
}
