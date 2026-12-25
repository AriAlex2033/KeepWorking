#if SHARED_CONTROL
import AppKit
import Combine
import ServiceManagement

/// The system is the only source of authority. An observed state is for the
/// UI only; never write a password, grant or authorization token to defaults.
/// First registration requires a foreground user action. A verified, already
/// approved older service may be refreshed before starting a session.
final class SharedControl: ObservableObject {
    typealias Connector = (@escaping () -> Void) -> PowerTransport?
    typealias UnregisterForUpdate = (@escaping (Error?) -> Void) -> Void
    static let shared: SharedControl = {
        guard getuid() > 0, case .verified(let team) = PowerBridge.identity(PowerBridge.client),
              let requirement = PowerBridge.requirement(PowerBridge.daemon,team:team),
              PowerRegistration.verifiedHelper(requirement), validManifest() else {
            return SharedControl(registration:.init(status:{ .unavailable },register:{},unregister:{}),
                                 connect:{ _ in nil }, reveal:{})
        }
        let service = SMAppService.daemon(plistName:PowerBridge.plist)
        let registration = PowerRegistration(status:{
            guard installed else { return .unavailable }
            return map(service.status)
        }, register:{ try service.register() }, unregister:{ try service.unregister() })
        return SharedControl(registration:registration,connect:{ PowerLink(requirement:requirement,lost:$0) },
                             reveal:{ SMAppService.openSystemSettingsLoginItems() },
                             unregisterForUpdate:{ service.unregister(completionHandler:$0) })
    }()

    static var installed: Bool {
        Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path == "/Applications"
    }

    static func validManifest(bundle: URL = Bundle.main.bundleURL) -> Bool {
        let file = bundle.appendingPathComponent("Contents/Library/LaunchDaemons/" + PowerBridge.plist)
        guard let data = try? Data(contentsOf:file), data.count < 16384,
              let values = try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              values["Label"] as? String == PowerBridge.daemon,
              values["BundleProgram"] as? String == "Contents/MacOS/"+PowerBridge.program,
              values["MachServices"] as? [String:Bool] == [PowerBridge.daemon:true],
              values["Program"] == nil, values["ProgramArguments"] == nil,
              values["AssociatedBundleIdentifiers"] as? [String] == [PowerBridge.client] else { return false }
        return true
    }

    // Some system versions report notFound until the very first daemon
    // registration. It never authorizes a connection. Manual setup is offered
    // only for an intact, signed bundle with a matching manifest.
    static func map(_ status:SMAppService.Status) -> PowerHelperState {
        switch status {
        case .enabled: return .enabled
        case .requiresApproval: return .needsApproval
        case .notRegistered, .notFound: return .unregistered
        @unknown default: return .unavailable
        }
    }

    enum Intent: Int, CaseIterable { case awake, fan }
    private struct Ticket {
        let started: Date
        let action: () -> Void
    }
    // An explicit click can continue after the macOS sheet finishes. The
    // ticket lives in this process only, and expires even across system sleep.
    private let clock: () -> Date
    private var tickets: [Intent:Ticket] = [:]
    private var watcher: Timer?
    @Published private(set) var waiting = Set<Intent>()
    var isWaiting: Bool { !waiting.isEmpty }

    private let native: PowerRegistration
    private let connect: Connector
    private let reveal: () -> Void
    private let unregisterForUpdate: UnregisterForUpdate?
    private var presenting = false
    private var lastRequest: TimeInterval?
    @Published private(set) var state: PowerHelperState
    @Published private(set) var failure: String?
    var status: PowerHelperState { native.status() }

    init(registration:PowerRegistration,connect:@escaping Connector,reveal:@escaping ()->Void,
         unregisterForUpdate:UnregisterForUpdate? = nil,
         now:@escaping () -> Date = Date.init) {
        clock = now
        native = registration
        self.connect = connect
        self.reveal = reveal
        self.unregisterForUpdate = unregisterForUpdate
        state = registration.status()
    }

    private final class HelperRefresh {
        enum Phase { case inspecting, reserving, unregistering, verifying }
        var phase: Phase = .inspecting
        var link: PowerTransport?
        let completion: (Bool) -> Void
        init(_ completion:@escaping (Bool)->Void) { self.completion = completion }
    }
    private var updating: HelperRefresh?

    /// Called before starting either lease. Replacing the bundle does not
    /// replace an already running daemon. Only a signed, known older peer that
    /// holds BOTH idle reservations may authorize this one-time transition.
    func refreshInstalledHelper(_ completion:@escaping (Bool)->Void) {
        precondition(Thread.isMainThread)
        guard updating == nil, !presenting, tickets.isEmpty, status == .enabled else {
            completion(false)
            return
        }
        let attempt = HelperRefresh(completion)
        updating = attempt
        inspect(attempt)
    }

    private func finish(_ attempt:HelperRefresh, _ success:Bool) {
        guard updating === attempt else { return }
        updating = nil
        attempt.link?.invalidate()
        attempt.link = nil
        refresh()
        attempt.completion(success && state == .enabled)
    }

    private func inspect(_ attempt:HelperRefresh) {
        let phase = attempt.phase
        // Losing a connection during unregister is expected. Old connection
        // errors and timeouts must never affect the fresh handshake.
        let failed = { [weak self,weak attempt] in
            guard let self, let attempt, self.updating === attempt,
                  attempt.phase == phase || (phase == .inspecting && attempt.phase == .reserving)
            else { return }
            self.finish(attempt,false)
        }
        attempt.link = open { DispatchQueue.main.async { failed() } }
        guard let remote = attempt.link?.remote else { finish(attempt,false); return }
        DispatchQueue.main.asyncAfter(deadline:.now()+5) { failed() }
        remote.handshake { [weak self,weak attempt] version in
            DispatchQueue.main.async {
                guard let self, let attempt, self.updating === attempt, attempt.phase == phase else { return }
                guard self.status == .enabled else { self.finish(attempt,false); return }
                if version == PowerBridge.protocolVersion { self.finish(attempt,true); return }
                guard phase == .inspecting, (1..<PowerBridge.protocolVersion).contains(version),
                      let unregister = self.unregisterForUpdate,
                      let peer = attempt.link?.remote else { self.finish(attempt,false); return }
                attempt.phase = .reserving
                peer.prepareRemoval { [weak self,weak attempt] reserved in
                    DispatchQueue.main.async {
                        guard let self, let attempt, self.updating === attempt,
                              attempt.phase == .reserving else { return }
                        guard reserved, self.status == .enabled else { self.finish(attempt,false); return }
                        attempt.phase = .unregistering
                        // Hold the peer until ServiceManagement confirms that
                        // the previous process exited. The synchronous variant
                        // returns too early to register a new executable.
                        unregister { error in
                            DispatchQueue.main.async { self.didUnregister(attempt,error) }
                        }
                    }
                }
            }
        }
    }

    private func didUnregister(_ attempt:HelperRefresh, _ error:Error?) {
        guard updating === attempt, attempt.phase == .unregistering else { return }
        attempt.link?.invalidate()
        attempt.link = nil
        guard error == nil else { finish(attempt,false); return }
        attempt.phase = .verifying
        // The system may deliver the stop callback before its registration
        // cache settles. Do not race an immediately following register().
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { self.registerUpdate(attempt) }
    }

    private func registerUpdate(_ attempt:HelperRefresh) {
        guard updating === attempt, attempt.phase == .verifying else { return }
        if status == .unregistered {
            // Do not use request(): a changed approval must remain pending
            // without opening Settings or replaying a user action.
            do { try native.register() }
            catch { if status != .enabled { finish(attempt,false); return } }
        }
        guard status == .enabled else { finish(attempt,false); return }
        inspect(attempt)
    }

    func refresh() {
        let next = status
        if state != next { state = next }
        if next.installed && failure != nil { failure = nil }
        guard !tickets.isEmpty else { return }
        let observed = clock()
        for key in Intent.allCases {
            guard let ticket = tickets[key] else { continue }
            if !(0..<90).contains(observed.timeIntervalSince(ticket.started)) || !next.installed {
                cancel(key)
            }
        }
        if next == .enabled, !tickets.isEmpty {
            // Separate from the system notification and any SwiftUI view
            // update. A stop, sleep or quit can still cancel before delivery.
            DispatchQueue.main.async { [weak self] in self?.deliverApproved() }
        }
    }

    private func deliverApproved() {
        guard !tickets.isEmpty else { return }
        guard status == .enabled else { cancelAll(); return }
        for key in Intent.allCases {
            guard let ticket = tickets[key] else { continue }
            cancel(key)
            guard (0..<90).contains(clock().timeIntervalSince(ticket.started)),status == .enabled else { continue }
            ticket.action()
        }
    }

    @discardableResult func request(_ intent:Intent, resume:@escaping () -> Void) -> PowerHelperState {
        cancel(intent)
        let result = request()
        guard result == .needsApproval else { return result }
        tickets[intent] = Ticket(started:clock(),action:resume)
        waiting.insert(intent)
        if watcher == nil {
            let timer = Timer(timeInterval:0.65,repeats:true) { [weak self] _ in self?.refresh() }
            timer.tolerance = 0.12
            watcher = timer
            RunLoop.main.add(timer,forMode:.common)
        }
        return result
    }

    func cancel(_ intent:Intent) {
        guard tickets.removeValue(forKey:intent) != nil else { return }
        waiting.remove(intent)
        if tickets.isEmpty { watcher?.invalidate(); watcher = nil }
    }
    func cancelAll() { Intent.allCases.forEach(cancel) }

    // The application registers its own signed daemon. The unrelated
    // "Open at Login" list and the system's approval switch remain untouched.
    func openSettings() {
        refresh()
        if state == .unregistered { request() }
        else if state.installed { reveal() }
    }

    deinit { watcher?.invalidate() }

    /// Both manual actions of a work mode can arrive on the same run loop.
    /// An existing pending approval must never be replaced or re-registered.
    @discardableResult func request() -> PowerHelperState {
        guard updating == nil else { return .unavailable }
        refresh()
        guard state == .unregistered || state == .needsApproval, !presenting else { return state }
        let now = ProcessInfo.processInfo.systemUptime
        if let since = lastRequest, now-since < 2 { return state }
        presenting = true
        lastRequest = now
        defer { presenting = false }
        failure = nil
        if state == .unregistered {
            var registrationError:NSError?
            do { try native.register() }
            catch { registrationError = error as NSError }
            // SMAppServiceErrorDomain 1 can accompany a successfully created
            // item that only needs approval. Read the authoritative status
            // after registration, before showing an actual setup failure.
            refresh()
            if !state.installed, let error = registrationError {
                failure = "\(error.domain) \(error.code)"
                NSLog("Keep Working registration failed (%@, %ld)",error.domain,error.code)
            }
        }
        if state == .needsApproval { reveal() }
        return state
    }

    func guardian(record:PowerRecord = .init()) -> ManagedPowerGuardian {
        let registration = PowerRegistration(status:native.status,register:{ [self] in
            let result = request()
            if result != .enabled && result != .needsApproval { throw PowerReply.failed }
        },unregister:{ [self] in
            defer { refresh() }
            cancelAll()
            try native.unregister()
            lastRequest = nil
        })
        return ManagedPowerGuardian(registration:registration,record:record,connect:connect)
    }

    func open(_ lost:@escaping ()->Void) -> PowerTransport? {
        guard status == .enabled else { return nil }
        return connect(lost)
    }
}

/// Reuse the same authenticated daemon, with a separate connection per fan
/// lease. Closing the power switch therefore never cancels fan control.
final class SharedCoolingSession: CoolingSession {
    private let service: SharedControl
    private var link: PowerTransport?
    private var ready = false
    private var closed = false
    private var approval: ((CoolingReply?)->Void)?
    private var pending = [UUID:(CoolingReply)->Void]()
    private var timeout: DispatchWorkItem?
    private var closing = false

    init(service:SharedControl = .shared) { self.service = service }

    func authorize(_ completion:@escaping (CoolingReply?)->Void) {
        guard link == nil, !closed, approval == nil, service.status == .enabled else {
            completion(.authorization)
            return
        }
        approval = completion
        link = service.open { [weak self] in DispatchQueue.main.async { self?.lost() } }
        guard let remote = link?.remote else { lost(); return }
        armTimeout()
        remote.handshake { [weak self] version in
            DispatchQueue.main.async {
                guard let self, !self.closed, let reply = self.approval else { return }
                guard version == PowerBridge.protocolVersion, self.service.status == .enabled else {
                    self.lost()
                    return
                }
                self.approval = nil
                self.timeout?.cancel()
                self.ready = true
                reply(nil)
            }
        }
    }

    func transmit(_ command:CoolingCommand,reply:@escaping (CoolingReply)->Void) {
        guard ready, !closed, !closing, let remote = link?.remote else { reply(.disconnected); return }
        if case .release = command {
            // A stop may be queued while the hardware is still acknowledging
            // the previous command. XPC delivers both in connection order.
            closing = true
        } else {
            guard pending.isEmpty else { reply(.occupied); return }
            guard service.status == .enabled else { invalidate(); reply(.authorization); return }
        }
        guard let data = try? JSONEncoder().encode(command), data.count <= CoolingWire.maxMessage else {
            invalidate()
            reply(.rejected)
            return
        }
        let id = UUID()
        pending[id] = reply
        armTimeout()
        remote.regulate(data) { [weak self] code in
            DispatchQueue.main.async {
                guard let self, !self.closed, let deliver = self.pending.removeValue(forKey:id) else { return }
                if self.pending.isEmpty { self.timeout?.cancel() }
                let result = UInt8(exactly:code).flatMap(CoolingReply.init(rawValue:)) ?? .disconnected
                deliver(result)
            }
        }
    }

    private func armTimeout() {
        timeout?.cancel()
        let check = DispatchWorkItem { [weak self] in self?.lost() }
        timeout = check
        DispatchQueue.main.asyncAfter(deadline:.now()+6,execute:check)
    }
    private func lost() {
        guard !closed else { return }
        let authorize = approval
        let deliveries = Array(pending.values)
        invalidate()
        authorize?(.disconnected)
        deliveries.forEach { $0(.disconnected) }
    }
    func invalidate() {
        closed = true
        ready = false
        timeout?.cancel()
        timeout = nil
        approval = nil
        pending.removeAll()
        link?.invalidate()
        link = nil
    }
    deinit { timeout?.cancel(); link?.invalidate() }
}
#endif
