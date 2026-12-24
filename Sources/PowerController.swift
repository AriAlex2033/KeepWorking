import AppKit
import Combine

/// All policy transitions run on the main thread. Tests inject readbacks,
/// clocks and a non-privileged guardian. Diagnostics install no event sources
/// and make no persistent, display or power changes.
final class PowerController: ObservableObject {
    @Published private(set) var phase: KeepAwakePhase = .off
    @Published private(set) var startedAt: Date?
    private(set) var displayStartedAt: Date?
    var currentSessionStart: Date? { startedAt ?? (displayActive ? displayStartedAt : nil) }
    var networkSymbol: String {
        switch networkKey {
        case "Wi-Fi 路径可用": return "wifi"
        case "有线网络路径可用": return "cable.connector"
        case "网络路径可用": return "network"
        case "无可用网络路径": return "wifi.slash"
        default: return "questionmark.circle"
        }
    }
    var shortNetwork: String {
        switch networkKey {
        case "Wi-Fi 路径可用": return wifiRSSI.map { "\($0) dBm" } ?? "Wi-Fi"
        case "有线网络路径可用": return "LAN"
        case "网络路径可用": return tr("有网络路径")
        case "无可用网络路径": return tr("无网络路径")
        default: return "—"
        }
    }
    var interrupted: Bool {
        phase == .off && ["系统禁睡未通过验证","心跳更新失败","常驻会话意外结束","防休眠请求失败"].contains(detailKey)
    }
    @Published private(set) var lidClosedAt: Date?
    @Published private(set) var snapshot: PowerSnapshot
    @Published private(set) var panelSnapshot: PanelSnapshot?
    @Published private(set) var locked = false
    @Published private(set) var screenAsleep: Bool?
    @Published private(set) var displayActive = false
    @Published private(set) var panelHoldActive = false
    @Published private(set) var wifiRSSI: Int?
    @Published private(set) var expectedOriginal: Bool?
    @Published private var detailKey = "使用原有睡眠设置"
    @Published private var panelKey = "正在读取"
    @Published private var networkKey = "正在检测"
    @Published var keepDisplayOn = false {
        didSet {
            guard keepDisplayOn != oldValue else { return }
            guard !diagnostics else {
                if keepDisplayOn { keepDisplayOn = false }
                return
            }
            refresh(explicitDisplayOn: keepDisplayOn)
            record("display", keepDisplayOn ? "请求保持屏幕常亮" : "已关闭常亮请求")
        }
    }
    @Published var lowBatteryThreshold: Int {
        didSet {
            guard (1...100).contains(lowBatteryThreshold) else {
                lowBatteryThreshold = min(100, max(1, lowBatteryThreshold))
                return
            }
            guard !diagnostics, oldValue != lowBatteryThreshold else { return }
            defaults?.set(lowBatteryThreshold, forKey: "lowBatteryThreshold")
            refresh()
        }
    }

    let log: ActivityLog
    @Published private var removingHelper = false
    @Published private(set) var repairingPower = false
    private var restartingLease = false
    private var repairStart: TimeInterval?
    private var lastRepair: TimeInterval?
    var isBusy: Bool { phase == .starting || phase == .stopping || removingHelper || repairingPower }
    var canAutoStart: Bool { guardian.helperState == .enabled }
    var helperStatus: String { tr(guardian.helperState.key) }
    var canUninstallHelper: Bool {
        !diagnostics && !isBusy && !isEnabled && !guardian.running && !guardian.pending && guardian.helperState.installed
    }
    var isEnabled: Bool { phase == .on }
    var sleepDisabled: Bool? { snapshot.sleepDisabled }
    var detail: String {
        if isEnabled && locked && sleepDisabled == false { return tr("锁屏期间仅保留防闲置休眠请求") }
        #if SHARED_CONTROL
        if phase == .off && detailKey == PowerHelperState.needsApproval.key && guardian.helperState == .enabled {
            return tr("使用原有睡眠设置")
        }
        #endif
        return tr(detailKey)
    }
    var panelStatus: String { tr(panelKey) }
    var closedDisplayStatus: String {
        guard isEnabled, keepDisplayOn else { return tr("请同时开启常驻和常亮") }
        if locked { return tr("屏幕已锁定") }
        guard displayActive, sleepDisabled == true, !sleeping else { return tr("正在核对内屏状态") }
        if panelHoldActive { return tr("已提前请求") }
        guard let current = panelSnapshot else { return tr("无法读取显示器状态") }
        if current.externalCount == 0 { return tr("仅内屏 · 已请求常亮") }
        return tr("合盖时核对")
    }
    var lidText: String { tr(snapshot.lidClosed.map { $0 ? "上盖已合上" : "上盖已打开" } ?? "上盖状态未知") }
    var powerText: String {
        let source = snapshot.powerSourceKnown ? (snapshot.onBattery ? "电池供电" : "电源供电") : "供电状态未知"
        return tr(source) + (snapshot.batteryPercent.map { " · \($0)%" } ?? "")
    }
    var networkText: String {
        tr(networkKey) + (wifiRSSI.map { " · \($0) dBm" } ?? "") + " · " + tr("未检测互联网")
    }

    private let diagnostics: Bool
    private let live: Bool
    private let inputs: PowerEnvironment
    private let guardian: PowerGuarding
    private let assertions: AwakeAssertions
    private let panel: PanelSession
    private let protection: PanelProtection
    private let approach = LidAngleMonitor()
    private var auditedClosures = Set<UUID>()
    private let defaults: UserDefaults?
    private var panelEvents: PanelEvents?
    private var powerEvents: PowerEvents?
    private var timer: Timer?
    private var panelWakeup: DispatchWorkItem?
    private var scheduledPanelCheck: TimeInterval?
    private var stoppingSince: Date?
    private var finalReason: String?
    private var stopCallbacks: [(Bool) -> Void] = []
    private var lastSample: Date?
    private var lastSeen: Date?
    private var sleeping = false
    private var sessionActive = true
    private var lockNotification = false
    private var previousThermal: ProcessInfo.ThermalState?
    private var lastMetrics: (date: Date, cpu: Double?, gpu: Double?, rpm: [Int], targets: [Int])?
    private var pendingReadback: TimeInterval?
    private var observing = false
    private var stoppedLogging = false
    private var reconciling = false
    private var lastSignal: Date?
    private var displayRetry: TimeInterval?
    private var displayAttempts = 0

    convenience init(diagnostics: Bool = false) {
        #if SHARED_CONTROL
        let controller = PowerRegistration.configured()
        #else
        let controller = diagnostics ? SessionGuardian() : PowerRegistration.configured()
        #endif
        self.init(inputs: PowerEnvironment(), guardian: controller, assertions: AwakeAssertions(),
                  panel: PanelSession(), log: ActivityLog(disabled: diagnostics),
                  defaults: diagnostics ? nil : .standard, live: !diagnostics, diagnostics: diagnostics)
    }

    init(inputs: PowerEnvironment, guardian: PowerGuarding, assertions: AwakeAssertions,
         panel: PanelSession, log: ActivityLog, defaults: UserDefaults? = nil,
         live: Bool = false, diagnostics: Bool = false, protection: PanelProtection? = nil) {
        self.inputs = inputs
        self.guardian = guardian
        self.assertions = assertions
        self.panel = panel
        self.protection = protection ?? (live && !diagnostics ? PanelProtection() : PanelProtection(acquire:{ _ in nil }))
        self.log = log
        self.defaults = defaults
        self.diagnostics = diagnostics
        self.live = live
        lowBatteryThreshold = min(100, max(1, defaults?.object(forKey: "lowBatteryThreshold") as? Int ?? 10))
        snapshot = inputs.power()
        panelSnapshot = inputs.panel()
        if snapshot.lidClosed == true { lidClosedAt = inputs.now() }
        locked = inputs.isLocked()
        previousThermal = inputs.thermal()
        if !diagnostics && guardian.pending {
            phase = .recoveryRequired
            expectedOriginal = guardian.original
            detailKey = "上次会话待恢复"
        }
        panel.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case let .attempted(count, accepted):
                self.record("retry", accepted ? "内屏重连请求已接受" : "内屏重连请求未被接受",
                            issue: !accepted, attempt: count)
            case let .recovered(count, duration):
                self.record("recovered", "内屏已恢复活动", attempt: count, duration: duration)
            case let .released(accepted):
                self.record("panel", accepted ? "已请求释放内屏重连" : "释放内屏重连失败", issue: !accepted)
            }
        }
        if diagnostics {
            panelKey = panelSnapshot?.hasAwakeBuiltIn == true ? "内屏在线且活动" : "正在读取"
            return
        }
        if let previous = log.previous, previous.kind != "app" || previous.title != "应用已退出" {
            record("gap", "上次退出未确认", issue: true, gapStart: previous.date)
        }
        record("app", "应用已启动")
        if phase == .recoveryRequired { record("error", detailKey, issue: true) }
        refresh()
        observing = true
        guard live else { return }
        // One upgrade-time check of a recent synchronous submission that
        // finished before the previous version could sample a disconnect.
        if let id = panelSnapshot?.onlineBuiltIn, let lid = log.recent.first(where:{ $0.kind == "lid" && $0.lidClosed == true }),
           log.recent.contains(where:{ $0.title == "已在合盖时请求保持内屏" &&
               (0...2).contains($0.date.timeIntervalSince(lid.date)) && ($0.duration ?? 0) > 0.10 }) {
            checkPanelPower(at:lid,panel:id)
        }
        panelEvents = PanelEvents(onLid: { [weak self] in self?.lidSignal() },
                                  onChange: { [weak self] in self?.panelChanged() })
        powerEvents = PowerEvents { [weak self] event in self?.receive(event) }
        let heartbeat = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(heartbeat, forMode: .common)
        timer = heartbeat
    }

    func receive(_ event: PowerEvent) {
        guard !diagnostics, !stoppedLogging else { return }
        switch event {
        case .sleep:
            #if SHARED_CONTROL
            if live { SharedControl.shared.cancelAll() }
            #endif
            sleeping = true
            dropPanelHold()
            assertions.releaseDisplay()
            displayActive = false
            record("sleep", "系统即将睡眠", issue: isEnabled)
        case .wake:
            sleeping = false
            record("wake", "系统已唤醒")
        case .screen(let asleep):
            if screenAsleep != asleep {
                screenAsleep = asleep
                record("screen", asleep ? "显示器已睡眠" : "显示器已唤醒", issue: asleep && displayActive && !locked)
            }
        case .lock(let value): lockNotification = value
        case .active(let value): sessionActive = value
        case .thermal: break
        case .powerPreferences:
            // Ignore self-generated notices, routine writes that leave the
            // setting intact and passive modes. An advisory event alone must
            // never authorize a write or start a power session.
            guard isEnabled, !repairingPower, guardian.ownsActiveSession,
                  sleepDisabled == true,
                  inputs.power().sleepDisabled == false else { return }
        case .network(let path):
            if networkKey != path {
                networkKey = path
                wifiRSSI = nil
                lastSignal = nil
                record("network", path, issue: path == "无可用网络路径")
            }
            if path == "Wi-Fi 路径可用" { powerEvents?.sampleWiFi() }
            return
        case .signal(let level):
            if networkKey == "Wi-Fi 路径可用" {
                if wifiRSSI != level { wifiRSSI = level }
                lastSignal = inputs.now()
            }
            return
        }
        refresh()
    }

    func refresh() { refresh(explicitDisplayOn: false) }

    // Inspect a verified session's panel first. The ordinary one-second
    // timer still owns renewals, retries and permission checks.
    func panelChanged() { refresh(explicitDisplayOn: false, panelEvent: true) }

    private func refresh(explicitDisplayOn: Bool, panelEvent: Bool = false) {
        guard !diagnostics, !stoppedLogging, !reconciling else { return }
        reconciling = true
        defer { reconciling = false }
        let now = inputs.now()
        let old = snapshot
        let observed = inputs.power()
        let inspectFirst = panelEvent && observed.lidClosed == true && observed.sleepDisabled == true &&
            wantsPanel && !repairingPower && guardian.ownsActiveSession
        // Only observe here. No transaction until fresh session, lock, battery,
        // thermal and assertion checks below. The driver rechecks the physical
        // topology and lid immediately before applying any display change.
        let readStart = inspectFirst ? inputs.uptime() : 0
        let firstPanel = inspectFirst ? inputs.panel() : nil
        // A display query can block across an unplug, unlock or lid reopening.
        // Re-evaluate the policy from fresh samples if that happened.
        let delayed = inspectFirst && inputs.uptime() - readStart > 0.1
        let power = delayed ? inputs.power() : observed
        if old != power { snapshot = power }
        let thermal = inputs.thermal()
        let isLocked = !sessionActive || lockNotification || inputs.isLocked()
        #if SHARED_CONTROL
        if live, SharedControl.shared.isWaiting,
           isLocked || sleeping || power.lidClosed == true || protectionReason(power, thermal) != nil {
            SharedControl.shared.cancelAll()
        }
        #endif
        if isLocked != locked {
            locked = isLocked
            if locked {
                dropPanelHold()
                assertions.releaseDisplay()
                displayActive = false
            }
            record("lock", locked ? "屏幕已锁定" : "锁屏已结束")
        }
        if old.lidClosed != power.lidClosed {
            lidClosedAt = power.lidClosed == true ? now : nil
            record("lid", power.lidClosed.map { $0 ? "已合盖" : "已开盖" } ?? "上盖状态未知",
                   detail: power.lidClosed == true && wantsPanel ? "提前检测" : "", observedAt: now)
            if live, old.lidClosed == false, power.lidClosed == true, wantsPanel,
               protectionReason(power,thermal) == nil, let lid = log.recent.first(where: { $0.kind == "lid" }),
               let id = panelSnapshot?.onlineBuiltIn ?? panel.identifiedPanel {
                checkPanelPower(at:lid, panel:id)
            }
        }
        if old.onBattery != power.onBattery || old.powerSourceKnown != power.powerSourceKnown {
            record("power", power.powerSourceKnown ? (power.onBattery ? "电池供电" : "电源供电") : "供电状态未知")
        }
        if previousThermal != thermal {
            previousThermal = thermal
            record("protection", "热压力变化", detail: String(thermal.rawValue), issue: thermal == .serious || thermal == .critical)
        }
        if let lastSeen, now.timeIntervalSince(lastSeen) > ActivityLog.gapInterval {
            record("gap", "采样中断，期间状态未知", issue: true, gapStart: lastSeen)
        }
        lastSeen = now
        if let lastSignal, now.timeIntervalSince(lastSignal) > ActivityLog.gapInterval, wifiRSSI != nil {
            wifiRSSI = nil
        }
        if keepDisplayOn || isEnabled || phase == .starting, let reason = protectionReason(power, thermal) {
            // End all active requests. In particular, the idle-display assertion
            // can itself keep an otherwise idle laptop awake on battery.
            finalReason = reason
            detailKey = reason
            if keepDisplayOn { keepDisplayOn = false }
            record("protection", reason, issue: true)
            if phase == .starting || isEnabled { endPower() }
        }
        if inspectFirst, !delayed, let firstPanel, wantsPanel, !repairingPower,
           guardian.ownsActiveSession, assertions.holdsSystem, assertions.holdsDisplay {
            refreshPanel(firstPanel)
        } else {
            checkGuardian()
            if locked, isEnabled, old.sleepDisabled == true, sleepDisabled == false, !repairingPower {
                record("power", "锁屏期间仅保留防闲置休眠请求", issue:true)
            }
            reconcileDisplay(explicitDisplayOn)
            refreshPanel(inputs.panel())
        }
        if phase == .stopping, let since = stoppingSince, now.timeIntervalSince(since) > 20,
           detailKey != "仍在等待系统恢复，请检查授权窗口" {
            detailKey = "仍在等待系统恢复，请检查授权窗口"
        }
        if !sleeping && (lastSample == nil || now.timeIntervalSince(lastSample!) >= ActivityLog.sampleInterval || now < lastSample!) {
            lastSample = now
            record("sample", "状态采样")
            if networkKey == "Wi-Fi 路径可用" { powerEvents?.sampleWiFi() }
        }
    }

    private func protectionReason(_ power: PowerSnapshot, _ thermal: ProcessInfo.ThermalState) -> String? {
        if thermal == .serious || thermal == .critical { return "热压力过高，已暂停常驻和常亮" }
        if power.onBattery, let battery = power.batteryPercent, battery <= lowBatteryThreshold {
            return "已到低电量阈值，已暂停常驻和常亮"
        }
        return nil
    }

    private func checkGuardian() {
        guard phase == .starting || isEnabled else { return }
        if restartingLease {
            if let start = repairStart, inputs.uptime() - start >= 6 { failSession("系统禁睡未通过验证") }
            return
        }
        if repairingPower {
            if guardian.ownsActiveSession && sleepDisabled == true, let original = guardian.original {
                expectedOriginal = original
                repairingPower = false
                repairStart = nil
                detailKey = "系统禁睡已读回验证"
                record("power", "禁睡设置已重新验证")
            } else {
                if let start = repairStart, inputs.uptime() - start >= 6 {
                    failSession("系统禁睡未通过验证")
                }
                return
            }
        }
        do { try guardian.heartbeat() }
        catch { failSession("心跳更新失败"); return }
        if phase == .starting {
            guard guardian.ownsActiveSession else { return }
            guard sleepDisabled == true, let original = guardian.original else {
                if pendingReadback == nil { pendingReadback = inputs.uptime() }
                if let since = pendingReadback, inputs.uptime() - since > 5 { failSession("系统禁睡未通过验证") }
                return
            }
            expectedOriginal = original
            do { try assertions.setSystem(true) }
            catch { failSession("防休眠请求失败"); return }
            phase = .on
            startedAt = inputs.now()
            detailKey = original ? "系统原本已禁睡，结束后保留原值" : "系统禁睡已读回验证"
            record("power", "常驻已开启", detail: detailKey)
        } else if !guardian.ownsActiveSession || sleepDisabled != true {
            // A normal automatic screen lock does not cancel a system-only
            // request. Keep its *existing* assertion while our original lease
            // is still valid. No new assertion, privileged session, panel
            // operation or wake here. Revalidate from scratch after unlock.
            if locked, sessionActive, !sleeping, !stoppedLogging, sleepDisabled == false,
               expectedOriginal == false, guardian.ownsActiveSession, guardian.helperState == .enabled,
               assertions.holdsSystem {
                return
            }
            if !repairChangedSetting() { failSession("系统禁睡未通过验证") }
        } else if !assertions.holdsSystem {
            record("error", "防休眠请求失效", issue: true)
            do {
                try assertions.setSystem(true)
                record("power", "防休眠请求已恢复")
            } catch { failSession("防休眠请求失败") }
        }
    }

    // Another power writer may clear SleepDisabled. Only the system switch
    // owns this lease. The display switch can change independently, even while
    // the service is acknowledging a close/begin cycle.
    // Never prompt, take over somebody else's lease, or fight repeated changes.
    private func repairChangedSetting() -> Bool {
        let now = inputs.uptime()
        guard isEnabled, guardian.ownsActiveSession, expectedOriginal == false,
              !stoppedLogging, !sleeping, !locked,
              sessionActive, !lockNotification, sleepDisabled == false,
              now - (lastRepair ?? -.infinity) >= 300,
              guardian.helperState == .enabled, inputs.power().sleepDisabled == false,
              !inputs.isLocked(), protectionReason(snapshot, inputs.thermal()) == nil else { return false }
        lastRepair = now
        repairStart = now
        restartingLease = true
        repairingPower = true
        detailKey = "禁睡设置有变，正在恢复"
        record("power", detailKey, issue: true)
        do { try guardian.requestStop() }
        catch {
            restartingLease = false
            repairingPower = false
            return false
        }
        return true
    }

    private func resumeVerifiedLease(_ result: PowerSessionResult) -> Bool {
        guard restartingLease else { return false }
        restartingLease = false
        let power = inputs.power()
        guard case .finished = result, isEnabled, repairingPower, !guardian.running,
              !guardian.pending, stopCallbacks.isEmpty,
              power.sleepDisabled == false, !stoppedLogging, sessionActive,
              !sleeping, !locked, !lockNotification, !inputs.isLocked(),
              protectionReason(power, inputs.thermal()) == nil, guardian.helperState == .enabled,
              let start = repairStart, (0..<6).contains(inputs.uptime() - start) else { return false }
        do {
            try guardian.start(recover:false, allowRegistration:false) { [weak self] reply in self?.finished(reply) }
            if live {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.12) { [weak self] in self?.refresh() }
            }
            return true
        } catch { return false }
    }

    private func reconcileDisplay(_ explicit: Bool) {
        if !keepDisplayOn || locked || sleeping {
            assertions.releaseDisplay()
            if displayActive { displayActive = false }
            displayAttempts = 0
            displayRetry = nil
            return
        }
        if displayActive && assertions.holdsDisplay { return }
        if displayActive {
            displayActive = false
            record("error", "常亮请求失效", issue: true)
        }
        if let due = displayRetry, inputs.uptime() < due { return }
        do {
            try assertions.setDisplay(true, wake: explicit && !inputs.isLocked())
            displayStartedAt = inputs.now()
            displayActive = true
            displayRetry = nil
            displayAttempts = 0
            record("display", "常亮请求已验证")
        } catch {
            displayAttempts += 1
            displayRetry = inputs.uptime() + [2.0, 10.0, 30.0, 60.0][min(displayAttempts - 1, 3)]
            record("error", "常亮请求失败", issue: true, attempt: displayAttempts)
        }
    }

    private var wantsPanel: Bool {
        isEnabled && (sleepDisabled == true || repairingPower) && keepDisplayOn && displayActive &&
        !locked && sessionActive && !lockNotification && !sleeping && !stoppedLogging
    }

    private func dropPanelHold() {
        approach.stop()
        protection.reset()
        if panelHoldActive { panelHoldActive = false }
    }

    private func lidSignal() {
        guard live, wantsPanel, !reconciling, snapshot.lidClosed == false,
              PanelDriver.lidIsClosed() == true else { return }
        // Sample immediately, but never ask WindowServer to reconfigure a
        // still-active panel. A forced "on" during its close transaction was
        // measured to stall for half a second and made the outage longer.
        panelChanged()
    }

    /// The audit runs on a separate, bounded utility queue. It cannot issue a
    /// display command or delay the reconnect path. A successful configuration
    /// does not mean power was continuous, and absence of evidence proves none.
    private func checkPanelPower(at lid:ActivityEntry,panel id:CGDirectDisplayID) {
        guard live, !stoppedLogging, lid.kind == "lid", lid.lidClosed == true, lid.awake,
              lid.display, !lid.locked, id != 0, !log.recent.contains(where:{ $0.auditedClosure == lid.id }),
              (0...7200).contains(Date().timeIntervalSince(lid.date)),
              Date().timeIntervalSince(lid.date) < inputs.uptime(),
              auditedClosures.insert(lid.id).inserted else { return }
        if auditedClosures.count > 120 { auditedClosures.formIntersection(log.recent.map(\.id)) }
        PanelAudit.schedule(panel:id,close:lid.date) { [weak self] interval in
            guard let self, !self.stoppedLogging, let interval,
                  self.log.recent.contains(where: { $0.id == lid.id }) else { return }
            let fm = DateFormatter()
            fm.locale = Locale(identifier:"en_US_POSIX")
            fm.dateFormat = "HH:mm:ss.SSS"
            var description = fm.string(from:interval.off)
            if let on = interval.on { description += " – " + fm.string(from:on) }
            // Use the actual transition time, not the time the system finished
            // publishing its messages. Do not attribute current CPU/RPM readings
            // or an unrelated display topology to that preceding instant.
            let seen = self.log.recent.contains {
                $0.kind == "panel" && $0.issue && $0.auditedClosure == nil &&
                $0.date >= lid.date.addingTimeInterval(-0.5) && $0.date <= (interval.on ?? interval.off.addingTimeInterval(1))
            }
            let event = ActivityEntry(date:interval.off,kind:"panel",title:"内屏供电中断",
                                      detail:description,issue:!seen,awake:lid.awake,display:lid.display,
                                      lidClosed:true,external:lid.external,duration:interval.duration,
                                      sleepDisabled:lid.sleepDisabled,panelAwake:false,
                                      displayRequested:lid.displayRequested,externalCount:lid.externalCount,
                                      auditedClosure:lid.id)
            self.log.append(event)
        }
    }

    private func refreshPanel(_ current: PanelSnapshot?) {
        let old = panelSnapshot
        if old != current {
            panelSnapshot = current
            if observing { recordTopology(previous: old, current: current) }
        }
        let wants = wantsPanel
        protection.update(current, open: snapshot.lidClosed.map { !$0 }, requested: wants,
                          now: inputs.uptime())
        if panelHoldActive != protection.isHeld {
            panelHoldActive = protection.isHeld
            if observing && panelHoldActive { record("panel", "已提前申请保持内屏") }
        }
        if live {
            approach.watch(wants && snapshot.lidClosed == false && current?.hasAwakeBuiltIn == true &&
                           current?.onlineExternal == true && inputs.canConfigure()) { [weak self] in self?.lidSignal() }
        }
        let status = panel.update(current, closed: snapshot.lidClosed,
                                  requested: isEnabled && keepDisplayOn,
                                  supported: inputs.canConfigure(), now: inputs.uptime(),
                                  suspended: locked || sleeping || !displayActive || sleepDisabled != true)
        if panelKey != status { panelKey = status }
        guard live, scheduledPanelCheck != panel.nextCheckAt else { return }
        panelWakeup?.cancel()
        panelWakeup = nil
        scheduledPanelCheck = panel.nextCheckAt
        guard let next = scheduledPanelCheck else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduledPanelCheck = nil
            self.panelWakeup = nil
            self.panelChanged()
        }
        panelWakeup = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, next - inputs.uptime()), execute: item)
    }

    private func recordTopology(previous: PanelSnapshot?, current: PanelSnapshot?) {
        guard let current else { record("panel", "无法读取显示器状态", issue: true); return }
        if previous?.externalCount != current.externalCount {
            record("external", current.externalCount > (previous?.externalCount ?? 0) ? "外接显示器已连接" : "外接显示器已断开",
                   detail: String(current.externalCount))
        }
        let expected = isEnabled && keepDisplayOn && !sleeping && !locked
        if previous?.onlineBuiltIn != current.onlineBuiltIn || previous == nil {
            let online = current.onlineBuiltIn != nil
            record("panel", online ? "内屏已上线" : "内屏已离线", issue: !online && expected)
        } else if previous?.hasAwakeBuiltIn != current.hasAwakeBuiltIn || previous?.activeBuiltIn != current.activeBuiltIn {
            record("panel", current.hasAwakeBuiltIn ? "内屏已活动" : "内屏停止活动", issue: !current.hasAwakeBuiltIn && expected)
        }
    }

    /// The wake switch never starts or stops a separately requested display
    /// assertion. A pending original value must be restored before a new start.
    func toggle() {
        guard !isBusy, !diagnostics, !stoppedLogging else { return }
        if isEnabled { endPower() }
        else if phase == .recoveryRequired && !guardian.pending {
            // launchd can finish crash recovery while the UI still offers
            // Recover. Verify that result without accidentally enabling sleep prevention.
            finished(.finished)
        } else {
            #if SHARED_CONTROL
            if live, !guardian.pending, guardian.helperState != .enabled,
               protectionReason(inputs.power(), inputs.thermal()) == nil {
                let result = SharedControl.shared.request(.awake) { [weak self] in
                    guard let self, !self.stoppedLogging, !self.isBusy, !self.isEnabled,
                          !self.sleeping, !self.locked, self.sessionActive, !self.inputs.isLocked(),
                          self.inputs.power().lidClosed != true, !self.guardian.pending,
                          self.guardian.helperState == .enabled else { return }
                    self.launch(recover:false,allowRegistration:false)
                }
                if result != .enabled {
                    phase = result == .needsApproval ? .off:.failed
                    detailKey = result == .unregistered ? "操作未完成":result.key
                    record("power",detailKey,issue:phase == .failed)
                    return
                }
            }
            #endif
            launch(recover: guardian.pending)
        }
    }

    func startAutomatically() {
        guard !diagnostics, !stoppedLogging, !isBusy, phase == .off, !guardian.pending else { return }
        let status = guardian.helperState
        guard status == .enabled else {
            detailKey = status == .unregistered ? "请先手动开启常驻并授权" : status.key
            record("power", detailKey, issue: true)
            return
        }
        launch(recover: false, allowRegistration: false)
    }

    func uninstallHelper(completion: @escaping (Bool) -> Void) {
        guard canUninstallHelper, !stoppedLogging else { completion(false); return }
        removingHelper = true
        guardian.uninstallHelper { [weak self] ok in
            self?.removingHelper = false
            #if SHARED_CONTROL
            self?.record("power", ok ? "已移除辅助程序" : "无法移除辅助程序", issue: !ok)
            #else
            self?.record("power", ok ? "已移除电源辅助程序" : "无法移除电源辅助程序", issue: !ok)
            #endif
            self?.completeStops(ok)
            completion(ok)
        }
    }

    func setMode(awake: Bool, display: Bool) {
        guard !isBusy, !diagnostics, !stoppedLogging else { return }
        #if SHARED_CONTROL
        if live && !awake { SharedControl.shared.cancel(.awake) }
        #endif
        if display != keepDisplayOn { keepDisplayOn = display }
        if awake != isEnabled { toggle() }
    }

    /// Exit path. Always drops the independent display assertion, even if
    /// no privileged wake session is running or authorization is pending.
    func stop(completion: @escaping (Bool) -> Void) {
        guard !diagnostics else { completion(true); return }
        #if SHARED_CONTROL
        if live { SharedControl.shared.cancelAll() }
        #endif
        if keepDisplayOn { keepDisplayOn = false }
        assertions.releaseDisplay()
        if displayActive { displayActive = false }
        stopCallbacks.append(completion)
        if removingHelper { return }
        if guardian.running {
            if phase != .stopping { endPower() }
        } else if guardian.pending {
            #if SHARED_CONTROL
            launch(recover: true, allowRegistration: false)
            #else
            launch(recover: true)
            #endif
        } else if phase == .recoveryRequired {
            finished(.finished)
        } else {
            assertions.release()
            phase = .off
            startedAt = nil
            completeStops(true)
        }
    }

    private func failSession(_ reason: String) {
        finalReason = reason
        record("error", reason, issue: true)
        endPower()
    }

    private func endPower() {
        guard phase != .stopping else { return }
        phase = .stopping
        restartingLease = false
        repairingPower = false
        repairStart = nil
        dropPanelHold()
        stoppingSince = inputs.now()
        detailKey = "正在恢复原来的睡眠设置"
        assertions.releaseSystem()
        panelWakeup?.cancel()
        panelWakeup = nil
        scheduledPanelCheck = nil
        panel.release(inputs.panel(), closed: inputs.power().lidClosed)
        do { try guardian.requestStop() }
        catch {
            detailKey = "心跳更新失败"
            record("error", detailKey, issue: true)
        }
        record("power", "正在恢复原来的睡眠设置")
    }

    private func launch(recover: Bool, allowRegistration: Bool = true) {
        guard !guardian.running else { return }
        if !recover, let reason = protectionReason(inputs.power(), inputs.thermal()) {
            phase = .failed
            detailKey = reason
            record("protection", reason, issue: true)
            return
        }
        finalReason = nil
        lastRepair = nil
        startedAt = nil
        pendingReadback = nil
        expectedOriginal = recover ? guardian.original : nil
        phase = recover ? .stopping : .starting
        stoppingSince = recover ? inputs.now() : nil
        if guardian.helperState == .enabled {
            detailKey = recover ? "正在恢复原来的睡眠设置" : "正在验证睡眠设置"
        } else {
            #if SHARED_CONTROL
            detailKey = guardian.helperState.key
            #else
            detailKey = recover ? "请授权恢复睡眠设置" : "请授权临时修改睡眠设置"
            #endif
        }
        record("power", detailKey)
        do {
            try guardian.start(recover: recover, allowRegistration: allowRegistration) { [weak self] result in self?.finished(result) }
        } catch { finished(.error("未能完成睡眠设置操作")) }
    }

    private func finished(_ result: PowerSessionResult) {
        if resumeVerifiedLease(result) { return }
        repairingPower = false
        repairStart = nil
        let unexpected = phase == .on || phase == .starting
        let stoppedForReason = finalReason
        finalReason = nil
        dropPanelHold()
        assertions.releaseSystem()
        snapshot = inputs.power()
        panel.release(inputs.panel(), closed: snapshot.lidClosed)
        startedAt = nil
        stoppingSince = nil
        if guardian.pending {
            phase = .recoveryRequired
            detailKey = "上次会话待恢复"
            let cause: String
            if case .error(let message) = result { cause = message }
            else { cause = detailKey }
            if guardian.helperState == .needsApproval || guardian.helperState == .unavailable {
                detailKey = guardian.helperState.key
            }
            record("error", cause, issue: true)
            completeStops(false)
            return
        }
        switch result {
        case .finished:
            if let original = expectedOriginal, sleepDisabled != original {
                phase = .failed
                detailKey = "睡眠原值未通过验证"
                record("error", detailKey, issue: true)
                completeStops(false)
                return
            }
            phase = .off
            if unexpected { record("error", "常驻会话意外结束", issue: true) }
            let restored = sleepDisabled == true ? "已恢复原值，系统原本已禁睡" : "已恢复原来的睡眠设置"
            detailKey = stoppedForReason ?? (unexpected ? "常驻会话意外结束" : restored)
            record("power", restored)
            completeStops(true)
        case .cancelled:
            phase = .off
            detailKey = "已取消授权"
            record("power", detailKey)
            completeStops(true)
        case .error(let message):
            #if SHARED_CONTROL
            if message == PowerHelperState.needsApproval.key && !guardian.pending {
                phase = .off
                detailKey = message
                record("power", message)
                completeStops(true)
                return
            }
            #endif
            phase = .failed
            detailKey = message
            record("error", message, issue: true)
            completeStops(false)
        }
    }

    private func completeStops(_ success: Bool) {
        let callbacks = stopCallbacks
        stopCallbacks.removeAll()
        callbacks.forEach { $0(success) }
    }

    func updateMetrics(cpu: Double?, gpu: Double?, rpm: [Int], targets: [Int]) {
        guard !diagnostics else { return }
        lastMetrics = (inputs.now(), cpu.flatMap { $0.isFinite ? $0 : nil },
                       gpu.flatMap { $0.isFinite ? $0 : nil }, rpm, targets)
    }

    func record(_ kind: String, _ title: String, detail: String = "", issue: Bool = false,
                attempt: Int? = nil, duration: TimeInterval? = nil, gapStart: Date? = nil,
                observedAt: Date? = nil) {
        guard !diagnostics, !stoppedLogging else { return }
        let now = observedAt ?? inputs.now()
        var entry = ActivityEntry(date: now, kind: kind, title: title, detail: detail, issue: issue,
                                  awake: isEnabled, display: displayActive, lidClosed: snapshot.lidClosed,
                                  panelOnline: panelSnapshot.map { $0.onlineBuiltIn != nil },
                                  panelActive: panelSnapshot?.activeBuiltIn,
                                  external: panelSnapshot.map { $0.externalCount > 0 },
                                  battery: snapshot.batteryPercent, onBattery: snapshot.onBattery,
                                  network: networkKey, attempt: attempt, duration: duration,
                                  screenAsleep: screenAsleep, locked: locked, wifiRSSI: wifiRSSI,
                                  sleepDisabled: sleepDisabled, gapStart: gapStart,
                                  panelAwake: panelSnapshot?.hasAwakeBuiltIn, powerSourceKnown: snapshot.powerSourceKnown,
                                  displayRequested: keepDisplayOn, externalCount: panelSnapshot?.externalCount,
                                  thermal: previousThermal?.rawValue)
        // Never carry old sensor values into a new wake cycle or a logging gap.
        if let values = lastMetrics, (0...15).contains(now.timeIntervalSince(values.date)), gapStart == nil {
            entry.cpu = values.cpu
            entry.gpu = values.gpu
            entry.rpm = values.rpm
            entry.targets = values.targets
        }
        log.append(entry)
    }

    func finishLogging() {
        guard !stoppedLogging else { return }
        record("app", "应用已退出")
        stoppedLogging = true
        dropPanelHold()
        timer?.invalidate()
        panelEvents?.stop()
        panelWakeup?.cancel()
        powerEvents = nil
        log.finish()
    }

    deinit {
        timer?.invalidate()
        panelWakeup?.cancel()
        assertions.release()
    }
}
