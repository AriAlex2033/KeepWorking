import CoreGraphics
import Foundation

/// Display transactions are scoped to an identified panel and a safe external
/// display, never to a guessed framebuffer ID. All times use monotonic uptime.
final class PanelSession {
    enum Event {
        case attempted(Int, accepted: Bool)
        case recovered(Int, duration: TimeInterval)
        case released(accepted: Bool)
    }

    var onEvent: ((Event) -> Void)?
    private var knownPanel: CGDirectDisplayID?
    private var lastSeenOpen: TimeInterval?
    private var restoredPanel: CGDirectDisplayID?
    private var attempts = 0
    private var retryAt: TimeInterval = 0
    private var awaitingReadback = false
    private var failedSince: TimeInterval?
    private var closedSince: TimeInterval?
    private var hadExternal = false
    var identifiedPanel: CGDirectDisplayID? { knownPanel }
    private(set) var nextCheckAt: TimeInterval?
    private let configure: (CGDirectDisplayID, Bool) -> Bool

    init(configure: @escaping (CGDirectDisplayID, Bool) -> Bool = { id, on in
        on ? PanelDriver.enable(id) : PanelDriver.disable(id)
    }) {
        self.configure = configure
    }

    func update(_ snapshot: PanelSnapshot?, closed: Bool?, requested: Bool,
                supported: Bool, now: TimeInterval, suspended: Bool = false) -> String {
        nextCheckAt = nil
        if !requested { release(snapshot, closed: closed) }
        if closed == false {
            if let visible = snapshot?.onlineBuiltIn {
                knownPanel = visible
                lastSeenOpen = now
            } else if now - (lastSeenOpen ?? -.infinity) > 2 {
                // Display removal can precede the lid event.
                knownPanel = nil
            }
            reset()
        }
        guard let snapshot = snapshot else { return "无法读取显示器状态" }
        let current = snapshot.hasAwakeBuiltIn ? "内屏在线且活动" :
            (snapshot.onlineBuiltIn == nil ? "内屏离线" : "内屏在线但未活动")
        guard requested, closed == true else { return current }
        guard !suspended else {
            hadExternal = false
            return current
        }
        if let other = snapshot.onlineBuiltIn, let knownPanel, other != knownPanel {
            return "内屏标识变化，请重新开盖"
        }
        // Readback is the only confirmation. One healthy observation ends the
        // failure streak, but never loses the ownership used by release().
        if snapshot.hasAwakeBuiltIn, attempts > 0, snapshot.onlineBuiltIn == knownPanel {
            onEvent?(.recovered(attempts, duration: max(0, now - (failedSince ?? now))))
            resetRetries()
        }
        guard snapshot.onlineExternal else {
            hadExternal = false
            return current
        }
        if !hadExternal {
            hadExternal = true
            closedSince = now
            retryAt = now
        }
        if snapshot.hasAwakeBuiltIn {
            // The lid event can arrive before WindowServer changes topology.
            let age = now - (closedSince ?? now)
            if age < 0.75 {
                nextCheckAt = now + (age < 0.12 ? 0.018 : 0.075)
            }
            return current
        }
        guard let target = knownPanel else { return "请开盖一次以识别内屏" }
        guard supported else { return "本系统不支持内屏重连" }
        if now < retryAt {
            nextCheckAt = awaitingReadback && attempts == 1 && now - (failedSince ?? now) < 0.48 ? min(retryAt,now+0.050) : retryAt
            return "正在等待内屏响应"
        }
        if failedSince == nil { failedSince = now }
        attempts += 1
        let accepted = configure(target, true)
        awaitingReadback = accepted
        if accepted && snapshot.onlineBuiltIn == nil { restoredPanel = target }
        onEvent?(.attempted(attempts, accepted: accepted))
        // No lifetime cap: the fifth independent outage must still reconnect
        // immediately, but a continuously unavailable panel backs off to 1/min.
        let delays: [TimeInterval] = [accepted ? 0.8 : 0.18, 1.2, 3, 6, 12, 24, 48, 60]
        retryAt = now + delays[min(attempts - 1, delays.count - 1)]
        // Read back a successful change promptly, but never resubmit at
        // the sampling rate. The transaction itself may have taken >200 ms.
        nextCheckAt = accepted && attempts == 1 ? now + 0.020 : retryAt
        return accepted ? "正在核对内屏状态" : "正在重试内屏重连"
    }

    func release(_ snapshot: PanelSnapshot?, closed: Bool?) {
        if let target = restoredPanel, closed == true, let snapshot = snapshot,
           snapshot.onlineExternal, snapshot.onlineBuiltIn == target {
            onRelease(target)
        }
        reset()
    }

    private func onRelease(_ target: CGDirectDisplayID) {
        let accepted = configure(target, false)
        onEvent?(.released(accepted: accepted))
    }

    private func resetRetries() {
        attempts = 0
        failedSince = nil
        awaitingReadback = false
        retryAt = 0
        nextCheckAt = nil
    }

    private func reset() {
        closedSince = nil
        restoredPanel = nil
        hadExternal = false
        resetRetries()
    }
}
