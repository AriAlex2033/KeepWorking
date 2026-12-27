import AppKit
import Combine
import ServiceManagement

/// UI state lives on the main run loop. All SMC reads run serially off-main.
/// Changes to draft and saved profiles never send a hardware request.
final class CoolingController: ObservableObject {
    @Published private(set) var sample = CoolingSample()
    @Published private(set) var mode: CoolingMode = .automatic
    @Published private(set) var saved: [CoolingProfile] = []
    @Published var draft = CoolingProfile()
    @Published private var message: String?
    var onEvent: ((String, Bool) -> Void)?

    var cpuTemperature: Double? { sample.cpu }
    var gpuTemperature: Double? { sample.gpu }
    var speeds: [Int] { sample.speeds }
    var targets: [Int] { sample.targets }
    var ranges: [ClosedRange<Int>] { sample.limits }
    var hasFans: Bool { (sample.fanCount ?? 0) > 0 }
    private var localCapable: Bool {
        LocalCoolingBuild.available && CoolingCapability.eligible(sample)
    }
    private var localReady: Bool {
        localCapable && sample.ready(at:Date(),guardedSession:true,allowHandoff:local != nil) &&
        (sample.free || local != nil) && !stopped && !sleeping
    }
    var needsRecovery: Bool {
        localCapable && local == nil && !releasing && FileManager.default.fileExists(atPath:CoolingWire.pending)
    }
    var supportsAutomaticRestore: Bool {
        #if SHARED_CONTROL
        return localCapable && SharedControl.shared.state == .enabled
        #else
        return CoolingBridge.team != nil && CoolingCapability.approved(ranges)
        #endif
    }
    var canControl: Bool {
        guard !busy, !stopped, !sleeping, !needsRecovery else { return false }
        if localCapable { return localReady }
        #if SHARED_CONTROL
        return false
        #else
        return sample.ready(at:Date()) && supportsAutomaticRestore && (sample.free || active != nil)
        #endif
    }
    var canTest: Bool { localCapable && canControl && local == nil }
    var busy: Bool { authorizing || preparing != nil || releasing }
    var canReturn: Bool { !releasing && (session != nil || local != nil || needsRecovery || wakeProfile != nil) }
    var controlProgress: String? {
        if releasing { return tr("正在恢复") }
        #if SHARED_CONTROL
        if authorizing { return tr("正在连接辅助程序") }
        #else
        if authorizing { return tr("等待授权") }
        #endif
        if let preparing { return tr(preparing == .probing ? "正在测试" : preparing.key) }
        if needsRecovery { return tr("等待恢复") }
        if wakeProfile != nil { return tr("等待恢复调速") }
        return nil
    }
    var status: String {
        if sleeping { return tr("睡眠期间暂停监测") }
        if needsRecovery { return tr("上次调速未结束，请点击系统自动恢复") }
        if preparing == .starting && !authorizing && !releasing && sample.automaticLanes &&
            (sample.modes.contains(3) || sample.speeds.contains(0)) {
            return tr("正在启动风扇，可能需要十几秒")
        }
        if busy, let message { return tr(message) }
        if wakeProfile != nil { return tr("开盖解锁后，读数正常时会恢复睡前调速。点“系统自动”可取消。") }
        guard let count = sample.fanCount else { return tr("尚未取得风扇读数") }
        if count == 0 { return tr("此设备没有风扇") }
        if active == nil && local == nil && (sample.modes.contains(1) || sample.testMode == 1) {
            return tr("风扇正在由其他工具控制")
        }
        if mode != .automatic { return tr(message ?? "调速已验证") }
        if localCapable {
            guard sample.ready(at:Date(),guardedSession:true,allowHandoff:local != nil) else { return tr(CoolingReply.sensors.key) }
            if !sample.free && local == nil { return tr("系统暂未开放风扇控制") }
            if let message { return tr(message) }
            #if SHARED_CONTROL
            if localReady {
                let state = SharedControl.shared.state
                return tr(state == .enabled ? "直接应用目标转速。只有点「测试调速」时才会进行测试。" : state.key)
            }
            #else
            if localReady { return tr("macOS 授权后将直接应用目标转速。") }
            #endif
            return tr("读数异常或热压力过高，已停止调速")
        }
        if let message { return tr(message) }
        if canControl { return tr("系统自动") }
        return tr("仅监测，尚未验证调速能力")
    }

    func temperature(_ source: CoolingSource) -> Double? { sample.temperature(source) }

    func range(for index: Int, linked: Bool) -> ClosedRange<Int> {
        if linked, let both = CoolingProfile.shared(ranges) { return both }
        if ranges.indices.contains(index) { return ranges[index] }
        return ranges.first ?? CoolingProfile.simulation
    }

    func preset(_ index: Int) -> CoolingProfile {
        let id = CoolingCurve.names.indices.contains(index) ? index : 1
        var p = CoolingProfile(name: CoolingCurve.names[id])
        p.linked = ranges.isEmpty || CoolingProfile.shared(ranges) != nil
        p.curves = (0..<2).map { CoolingCurve.preset(id, in: range(for: $0, linked: p.linked)) }
        p.adapt(to: ranges)
        return p
    }

    func validated(_ profile: CoolingProfile) -> CoolingProfile? {
        guard profile.wellFormed else { return nil }
        var result = profile
        result.adapt(to: ranges.isEmpty ? [CoolingProfile.simulation] : ranges)
        return result
    }

    private let prefs: UserDefaults
    private let collectionKey = "KWFanProfiles.v1"
    private let lastKey = "KWFanLastApplied.v1"
    private let reader = CoolingReader()
    private let worker = DispatchQueue(label: "local.ari.LidStay.readSensors", qos: .utility)
    private var timer: Timer?
    private var subscriptions = Set<AnyCancellable>()
    private var reading = false
    private var generation = 0
    private var sleeping = false
    private var stopped = false
    private var restorePending = false
    // A one-shot continuation for this process only. Startup is governed by
    // the separate autoFan preference and must never consume this request.
    @Published private var wakeProfile: CoolingProfile?
    private var wakeDeadline: TimeInterval = 0
    private var initialDraftID: UUID?
    private var session: NSXPCConnection?
    var runningCurveName: String? {
        guard mode == .curve, let active, active.mode == .curve else { return nil }
        return CoolingCurve.names.contains(active.name) ? tr(active.name) : active.name
    }
    private var active: CoolingProfile?
    private var requestedPreset: (index: Int, profile: CoolingProfile)?

    /// A work mode describes the applied fan policy, never a draft or a
    /// pending / rejected request. An edited curve can keep its original name.
    func confirmsPreset(_ index: Int) -> Bool {
        guard !busy, !needsRecovery, wakeProfile == nil else { return false }
        if index == -1 {
            return mode == .automatic && active == nil && local == nil &&
                !sample.modes.contains(1) && sample.testMode != 1
        }
        guard let requestedPreset, requestedPreset.index == index,
              let active, mode == .curve else { return false }
        return active == requestedPreset.profile
    }
    private var sendingSince: Date?
    @Published private var releasing = false
    @Published private var preparing: CoolingReply?
    @Published private var authorizing = false
    private var local: CoolingSession?
    // Keep a background fan heartbeat responsive without acquiring an
    // idle-sleep assertion. The power controls remain independent.
    private var fanActivity: NSObjectProtocol?
    private var localRequest: CoolingCommand?
    private var releaseWaiters: [(Bool) -> Void] = []
    private let interactive: Bool
    private let allowEnrollment: Bool
    private let makeSession: () -> CoolingSession?
    private var reportedTracking = false
    private var localRestoreOnly = false

    init(defaults: UserDefaults = .standard, monitoring: Bool = true, interactive: Bool = true, allowEnrollment: Bool = true,
         makeSession: @escaping () -> CoolingSession? = LocalCoolingBuild.make) {
        self.interactive = interactive
        self.allowEnrollment = allowEnrollment
        self.makeSession = makeSession
        prefs = defaults
        if let data = prefs.data(forKey: collectionKey), data.count <= 4_000_000,
           let profiles = try? JSONDecoder().decode([CoolingProfile].self, from: data),
           validCollection(profiles) { saved = profiles }
        initialDraftID = draft.id
        guard monitoring else { return }

        let center = NSWorkspace.shared.notificationCenter
        center.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.sleep() }.store(in: &subscriptions)
        center.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.wake() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                    self?.stopIfNeeded()
                }
                self?.poll()
            }.store(in: &subscriptions)
        let tick = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.poll() }
        tick.tolerance = 0.18
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
        poll()
    }

    private func validCollection(_ profiles: [CoolingProfile]) -> Bool {
        profiles.count <= 128 && Set(profiles.map(\.id)).count == profiles.count &&
            profiles.allSatisfy(\.wellFormed)
    }

    @discardableResult
    func replaceProfiles(_ profiles: [CoolingProfile]) -> Bool {
        guard validCollection(profiles) else { return false }
        let adjusted = profiles.compactMap(validated)
        guard adjusted.count == profiles.count,
              let data = try? JSONEncoder().encode(adjusted), data.count <= 4_000_000 else { return false }
        prefs.set(data, forKey: collectionKey)
        saved = adjusted
        return true
    }

    @discardableResult
    func save(_ profile: CoolingProfile) -> Bool {
        var next = saved
        if let index = next.firstIndex(where: { $0.id == profile.id }) { next[index] = profile }
        else { next.append(profile) }
        return replaceProfiles(next)
    }

    func remove(_ id: UUID) { replaceProfiles(saved.filter { $0.id != id }) }

    private func poll() {
        guard !stopped, !sleeping else { return }
        let now = Date()
        if let sent = sendingSince, !(0...6).contains(now.timeIntervalSince(sent)) { stopIfNeeded() }
        if sample.fanCount != nil || sample.cpu != nil || sample.gpu != nil,
           !(0...4).contains(now.timeIntervalSince(sample.captured)) {
            sample = CoolingSample()
            stopIfNeeded()
        }
        guard !reading else { return }
        reading = true
        let current = generation
        worker.async { [weak self, reader] in
            let next = reader.read()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading = false
                guard !self.stopped, !self.sleeping, current == self.generation else { return }
                self.receive(next)
            }
        }
    }

    func receive(_ next: CoolingSample) {
        guard (0...4).contains(Date().timeIntervalSince(next.captured)) else {
            sample = CoolingSample()
            stopIfNeeded()
            return
        }
        let previous = ranges
        sample = next
        if previous != ranges && !ranges.isEmpty {
            if draft.id == initialDraftID {
                draft = preset(1)
            } else if let adjusted = validated(draft), adjusted != draft { draft = adjusted }
            initialDraftID = nil
        }
        if local != nil {
            guard !releasing, !localRestoreOnly else { return }
            guard previous == ranges, localReady else { stopIfNeeded(); return }
            if !authorizing { sendLocal() }
        } else if active != nil {
            guard previous == ranges, canControl else { stopIfNeeded(); return }
            sendProfile()
        } else if wakeProfile != nil {
            resumeAfterWake()
        } else if restorePending && next.fanCount != nil {
            restorePending = false
            restoreLast()
        }
    }

    func restoreLast() {
        guard !stopped, !sleeping, active == nil else { return }
        if sample.fanCount == nil { restorePending = true; return }
        guard let data = prefs.data(forKey: lastKey), data.count <= 64000,
              let previous = try? JSONDecoder().decode(CoolingProfile.self, from: data),
              let profile = validated(previous) else { return }
        if profile.mode == .curve || profile.mode == .fixed { draft = profile }
        // Startup can reuse a previously approved daemon, never install one.
        #if SHARED_CONTROL
        guard localCapable, local == nil, canControl, SharedControl.shared.status == .enabled else { return }
        startLocal(.apply(profile), allowRegistration:false)
        #else
        if supportsAutomaticRestore, canControl, SMAppService.daemon(plistName: CoolingBridge.service).status == .enabled {
            start(profile, allowRegistration: false)
        }
        #endif
    }

    func applyPreset(_ index: Int) {
        guard CoolingCurve.names.indices.contains(index) else { return }
        draft = preset(index)
        requestedPreset = (index, draft)
        apply(draft)
    }

    func fullSpeed() {
        var profile = preset(1)
        profile.mode = .full
        apply(profile)
    }

    func apply(_ profile: CoolingProfile) {
        cancelPendingResume()
        if profile.mode == .automatic { automatic(); return }
        guard let checked = validated(profile) else {
            onEvent?(tr("风扇配置无效"), true)
            return
        }
        guard canControl else { onEvent?(status, true); return }
        if localCapable { startLocal(.apply(checked)); return }
        #if !SHARED_CONTROL
        if interactive { start(checked, allowRegistration:true) }
        #endif
    }

    #if !SHARED_CONTROL
    private func start(_ profile: CoolingProfile, allowRegistration: Bool) {
        guard canControl, let requirement = CoolingBridge.requirement(for: CoolingBridge.daemon) else { return }
        if session == nil {
            let service = SMAppService.daemon(plistName: CoolingBridge.service)
            if allowRegistration, service.status == .notRegistered {
                do { try service.register() }
                catch { fail("请检查风扇辅助程序授权"); return }
            }
            guard service.status == .enabled else { fail("请检查风扇辅助程序授权"); return }
            let connection = NSXPCConnection(machServiceName: CoolingBridge.daemon, options: .privileged)
            connection.setCodeSigningRequirement(requirement)
            connection.remoteObjectInterface = NSXPCInterface(with: CoolingChannel.self)
            let lost: () -> Void = { [weak self, weak connection] in
                DispatchQueue.main.async { [weak self, weak connection] in
                    guard let self, let connection, self.session === connection else { return }
                    self.stopIfNeeded()
                }
            }
            connection.interruptionHandler = lost
            connection.invalidationHandler = lost
            session = connection
            connection.resume()
        }
        active = profile
        message = "正在核验风扇响应"
        sendProfile()
    }

    #endif

    private func sendProfile() {
        guard let connection = session, let profile = active, sendingSince == nil,
              let encoded = try? JSONEncoder().encode(profile) else { return }
        sendingSince = Date()
        let finish: (Bool) -> Void = { [weak self, weak connection] ok in
            DispatchQueue.main.async { [weak self, weak connection] in
                guard let self, let connection, self.session === connection else { return }
                self.sendingSince = nil
                guard ok else { self.stopIfNeeded(); return }
                guard self.active == profile else { self.sendProfile(); return }
                if self.mode != profile.mode || self.message != nil {
                    self.mode = profile.mode
                    self.message = nil
                    self.prefs.set(encoded, forKey: self.lastKey)
                    self.onEvent?(self.status, false)
                }
            }
        }
        guard let remote = connection.remoteObjectProxyWithErrorHandler({ _ in finish(false) }) as? CoolingChannel else {
            finish(false); return
        }
        remote.refresh(encoded, reply: finish)
    }

    private func fail(_ key: String) {
        message = key
        onEvent?(tr(key), true)
    }

    private func stopIfNeeded() {
        cancelPendingResume()
        guard session != nil || local != nil else { return }
        prefs.removeObject(forKey: lastKey)
        end(reason: "风扇保护已触发")
    }

    private func end(reason: String? = nil, resumeOnWake: CoolingProfile? = nil, done: ((Bool) -> Void)? = nil) {
        #if SHARED_CONTROL
        if interactive && allowEnrollment { SharedControl.shared.cancel(.fan) }
        #endif
        restorePending = false
        wakeProfile = resumeOnWake
        active = nil
        mode = .automatic
        sendingSince = nil
        if releasing {
            if let done { releaseWaiters.append(done) }
            return
        }
        if let channel = local {
            if authorizing {
                finishLocal(channel, result: .cancelled)
                done?(true)
                return
            }
            releasing = true
            preparing = nil
            message = "正在恢复"
            if let done { releaseWaiters.append(done) }
            let ack: (CoolingReply) -> Void = { [weak self, weak channel] reply in
                guard let self, let channel, self.local === channel else { return }
                let ok = reply == .automatic
                self.finishLocal(channel, result:ok ? .automatic:.restoreFailed, reason:ok ? reason:nil)
            }
            channel.transmit(.release, reply:ack)
            DispatchQueue.main.asyncAfter(deadline:.now()+6) { ack(.restoreFailed) }
            return
        }
        guard let old = session else {
            if !releasing && reason == nil && !needsRecovery { message = nil }
            done?(!releasing)
            return
        }
        releasing = true
        session = nil
        message = "正在核验风扇响应"
        var finished = false
        let complete: (Bool) -> Void = { [weak self] ok in
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                old.invalidate()
                self?.releasing = false
                if !ok { self?.fail("未确认风扇已交回系统") }
                else if let reason { self?.fail(reason) }
                else {
                    self?.message = nil
                    self?.onEvent?(tr("系统自动"), false)
                }
                done?(ok)
                self?.completeWaiters(ok)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { complete(false) }
        let remote = old.remoteObjectProxyWithErrorHandler { _ in complete(false) } as? CoolingChannel
        remote?.releaseFans(reply: complete)
    }

    func automatic() {
        prefs.removeObject(forKey: lastKey)
        end()
    }

    func returnToSystem() {
        cancelPendingResume()
        if needsRecovery { startLocal(.release) }
        else { automatic() }
    }

    func prepareToQuit(_ ready:@escaping (Bool)->Void) { end(done:ready) }

    func cancelPendingResume() {
        restorePending = false
        if wakeProfile != nil { wakeProfile = nil }
    }

    private func sleep() {
        guard !sleeping else { return }
        var resume: CoolingProfile?
        #if SHARED_CONTROL
        // A test, an unconfirmed edit, and an interrupted session must not
        // become active merely because the computer wakes up.
        if !busy, !stopped, local != nil, mode != .automatic,
           case .apply(let requested)? = localRequest, requested == active,
           SharedControl.shared.status == .enabled {
            resume = active
        }
        #endif
        sleeping = true
        generation += 1
        sample = CoolingSample()
        end(resumeOnWake:resume)
    }

    private func wake() {
        if sleeping, wakeProfile != nil { wakeDeadline = ProcessInfo.processInfo.systemUptime + 90 }
        sleeping = false
        worker.async { [reader] in reader.reset() }
        poll()
    }

    private func resumeAfterWake() {
        #if SHARED_CONTROL
        guard let profile = wakeProfile, !sleeping, !releasing else { return }
        guard !stopped, !busy, local == nil, active == nil,
              ProcessInfo.processInfo.systemUptime < wakeDeadline,
              !needsRecovery, sample.testMode != 1, !sample.modes.contains(1),
              sample.pressure.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              SharedControl.shared.status == .enabled else {
            cancelPendingResume()
            return
        }
        // Wait for live sensor data and an interactive wake. Never queue a
        // command for the helper to retry, and never request new approval.
        guard localReady, sample.free, !PowerEnvironment().isLocked(),
              PowerSnapshot.read().lidClosed == false else { return }
        cancelPendingResume()
        guard validated(profile) == profile else { return }
        startLocal(.apply(profile), allowRegistration:false)
        #endif
    }

    func shutdown() {
        stopped = true
        timer?.invalidate()
        subscriptions.removeAll()
        end()
    }

    #if !SHARED_CONTROL
    func uninstallHelper(completion: @escaping (Bool) -> Void) {
        prefs.removeObject(forKey: lastKey)
        end { verified in
            guard verified else { completion(false); return }
            let helper = SMAppService.daemon(plistName: CoolingBridge.service)
            guard helper.status != .notRegistered && helper.status != .notFound else { completion(true); return }
            do { try helper.unregister(); completion(true) } catch { completion(false) }
        }
    }

    #endif

    deinit {
        if let fanActivity { ProcessInfo.processInfo.endActivity(fanActivity) }
        timer?.invalidate()
        session?.invalidate()
        local?.invalidate()
    }
}

extension CoolingController {
    func testFans() {
        guard canTest else { return }
        cancelPendingResume()
        startLocal(.check)
    }

    private func startLocal(_ request: CoolingCommand, allowRegistration:Bool = true) {
        guard interactive, !stopped, !sleeping, !releasing, !authorizing else { return }
        #if SHARED_CONTROL
        if local == nil {
            let service = SharedControl.shared
            let grant: PowerHelperState
            if allowRegistration && allowEnrollment {
                let originalDraft = draft
                grant = service.request(.fan) { [weak self] in
                    guard let self, self.local == nil, !self.busy, self.draft == originalDraft,
                          !self.sleeping, !self.stopped, self.interactive,
                          !PowerEnvironment().isLocked(), PowerSnapshot.read().lidClosed != true,
                          SharedControl.shared.status == .enabled else { return }
                    if case .release = request {
                        guard self.needsRecovery else { return }
                    } else {
                        guard self.localReady, self.canTest else { return }
                    }
                    self.startLocal(request,allowRegistration:false)
                }
            } else { grant = service.status }
            guard grant == .enabled else {
                message = nil
                onEvent?(tr(grant.key),grant != .needsApproval)
                return
            }
        }
        #endif
        if case .release = request { localRestoreOnly = true }
        else { guard localReady else { return } }
        localRequest = request
        if local != nil {
            message = "正在调节转速"
            sendLocal()
            return
        }
        guard let client = makeSession() else { fail(CoolingReply.authorization.key); return }
        local = client
        if timer != nil {
            fanActivity = ProcessInfo.processInfo.beginActivity(options:[.userInitiatedAllowingIdleSystemSleep],
                                                               reason:"Monitor active fan control")
        }
        reportedTracking = false
        authorizing = true
        switch request {
        case .apply: preparing = .starting
        case .check: preparing = .probing
        case .release: preparing = nil
        }
        #if SHARED_CONTROL
        message = "正在连接辅助程序"
        #else
        message = "等待 macOS 授权调速"
        #endif
        client.authorize { [weak self,weak client] error in
            guard let self, let client, self.local === client else { return }
            self.authorizing = false
            if let error { self.finishLocal(client,result:error); return }
            guard self.localRestoreOnly || self.localReady else {
                self.finishLocal(client,result:.sensors)
                return
            }
            self.message = self.preparing?.key ?? "正在恢复"
            self.sendLocal()
        }
    }

    private func sendLocal() {
        guard let client = local, let request = localRequest, sendingSince == nil,
              !releasing, !authorizing else { return }
        let sentAt = Date()
        sendingSince = sentAt
        client.transmit(request) { [weak self,weak client] result in
            guard let self,let client,self.local === client,!self.releasing else { return }
            self.sendingSince = nil
            if result.failed || result == .automatic || result == .testPassed {
                self.finishLocal(client,result:result)
                return
            }
            if result == .probing || result == .starting || result == .resuming {
                // Only an explicit diagnostic can report a test. A control
                // request must never be silently converted into one.
                switch (request,result) {
                case (.check,.probing), (.apply,.starting), (.apply,.resuming): break
                default: self.end(reason:CoolingReply.rejected.key); return
                }
                if result == .resuming && self.preparing != result {
                    self.reportedTracking = false
                    self.onEvent?(tr(result.key),false)
                }
                self.preparing = result
                self.message = result.key
                // Poll faster only while waiting for a rotor to start.
                // Use a single timer and never overlap control requests.
                if result != .probing {
                    self.timer?.fireDate = Date(timeIntervalSinceNow:0.22)
                }
                return
            }
            self.preparing = nil
            if self.timer != nil && Date().timeIntervalSince(sentAt) >= 1.5 { self.poll() }
            guard case .apply(let accepted) = request else {
                self.end(reason:CoolingReply.rejected.key)
                return
            }
            if case .apply(let newer) = self.localRequest, newer != accepted {
                self.sendLocal()
                return
            }
            let changed = self.active != accepted
            if changed { self.reportedTracking = false }
            self.active = accepted
            self.mode = accepted.mode
            self.message = result == .responding ? "正在调节转速" : result.key
            if changed, let encoded=try? JSONEncoder().encode(accepted) {
                self.prefs.set(encoded,forKey:self.lastKey)
            }
            // A curve moving in and out of tolerance is normal. Announce
            // its first confirmation, not every fluctuation as a restart.
            if changed || (result == .tracking && !self.reportedTracking) {
                self.onEvent?(tr(result.key),false)
            }
            if result == .tracking { self.reportedTracking = true }
        }
    }

    private func finishLocal(_ channel:CoolingSession, result:CoolingReply, reason:String?=nil) {
        guard local === channel else { return }
        if let fanActivity {
            ProcessInfo.processInfo.endActivity(fanActivity)
            self.fanActivity = nil
        }
        if result != .automatic || reason != nil { cancelPendingResume() }
        local = nil
        channel.invalidate()
        localRequest = nil
        localRestoreOnly = false
        reportedTracking = false
        active = nil
        preparing = nil
        authorizing = false
        releasing = false
        sendingSince = nil
        mode = .automatic
        let key = reason ?? result.key
        message = (result == .automatic && reason == nil) ? nil : key
        onEvent?(tr(key),reason != nil || (result.failed && result != .cancelled))
        completeWaiters(result == .automatic || result == .testPassed)
    }

    private func completeWaiters(_ ok:Bool) {
        let all = releaseWaiters
        releaseWaiters.removeAll()
        for item in all { item(ok) }
    }
}
