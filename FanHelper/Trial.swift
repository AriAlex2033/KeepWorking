import Foundation

/// A local session must actually move both rotors upward and prove that it can
/// give both back to the system. No durable permission or compatibility entry
/// is created. The test is driven by fresh GUI heartbeats so it can be cancelled.
final class CoolingTrial {
    let regulator: CoolingRegulator
    private let board: CoolingDevice
    private var baseline: CoolingSample?
    private var firstTest: Date?
    private var trialProfile: CoolingProfile?
    private var testOnly: Bool?
    private var qualified = false
    private var closed = false
    private var unmatchedSince: Date?
    private var lastHeartbeat: Date?
    private var worstError: Int?
    private var previousTarget: [Int] = []

    init(_ board: CoolingDevice, journal: CoolingJournal) {
        self.board = board
        regulator = CoolingRegulator(board,journal,guardedSession:true)
    }

    private func stop(_ result: CoolingReply) -> CoolingReply {
        closed = true
        guard regulator.release() else { return .restoreFailed }
        if baseline != nil || result == .automatic || result == .testPassed {
            let after = board.sample()
            guard after.free, after.modes.count == 2 else { return .restoreFailed }
        }
        return result
    }

    func cancel() -> CoolingReply { stop(.automatic) }

    private func valid(_ s: CoolingSample, at now: Date) -> Bool {
        s.fanCount == 2 && s.localLayout && board.verified(s.limits)
            && s.ready(at:max(now,s.captured),guardedSession:true)
    }

    func step(_ command: CoolingCommand, at now: Date) -> CoolingReply {
        guard !closed else { return .disconnected }
        let intent: CoolingProfile?
        switch command {
        case .release: return cancel()
        case .check: intent = nil
        case .apply(let p):
            guard p.wellFormed, p.mode != .automatic else { return stop(.rejected) }
            intent = p
        }
        if let lastHeartbeat, !(0..<5).contains(now.timeIntervalSince(lastHeartbeat)) {
            return stop(.disconnected)
        }
        lastHeartbeat = now
        if let testOnly, testOnly != (intent == nil) { return stop(.rejected) }
        testOnly = intent == nil
        let sample = board.sample()
        guard valid(sample, at:now) else {
            return stop(sample.testMode == 1 ? .occupied : .sensors)
        }
        if !qualified {
            if baseline == nil {
                guard sample.free, !regulator.pending else { return stop(.occupied) }
                // Never lower a rotary target for a capability check, even
                // when one side is already well above the nominal idle speed.
                baseline = sample
                firstTest = now
                var probe = CoolingProfile()
                probe.mode = .fixed
                probe.linked = false
                probe.fixed = sample.limits.indices.map { i in
                    min(sample.limits[i].upperBound,max(sample.speeds[i],sample.targets[i],sample.limits[i].lowerBound) + 450)
                }
                trialProfile = probe
            }
            guard let start = firstTest, let original = baseline, let probe = trialProfile else { return stop(.rejected) }
            let elapsed = now.timeIntervalSince(start)
            guard (0..<12).contains(elapsed) else { return stop(.stalled) }
            // Compare tachometers with the target that was actually in force
            // when sampled, even if the hot-die floor changes this heartbeat.
            let requested = regulator.lastDemand
            guard regulator.refresh(probe,now:now) else { return stop(regulator.failure) }
            guard elapsed >= 0.7, sample.modes == [1,1], sample.targets == requested else { return .probing }
            let moved = requested.indices.allSatisfy { i in
                let rpm = sample.speeds[i], initial = original.speeds[i], target = requested[i]
                if initial+130 >= target { return abs(rpm-target) <= max(100,target/20) }
                return rpm >= initial + 110
            }
            guard moved else { return .probing }
            guard regulator.release() else { return stop(.restoreFailed) }
            let automatic = board.sample()
            guard valid(automatic,at:now), automatic.free else { return stop(.restoreFailed) }
            qualified = true
            if testOnly == true { return stop(.testPassed) }
        }
        guard let profile = intent else { return stop(.rejected) }
        guard regulator.refresh(profile, now:now) else { return stop(regulator.failure) }
        let response = board.sample()
        let requested = regulator.lastDemand
        guard valid(response,at:now), response.modes == [1,1], response.targets == requested else {
            return stop(.refused)
        }
        let differences = requested.indices.map { abs(response.speeds[$0]-requested[$0]) }
        let tracking = requested.indices.allSatisfy { differences[$0] <= max(100,requested[$0]/12) }
        if tracking {
            unmatchedSince = nil
            worstError = nil
        } else {
            let worst = differences.max() ?? 0
            // Moving toward a still-changing curve is expected. A stable,
            // unresponsive set point must not be shown as verified.
            if unmatchedSince == nil || worst + 125 < (worstError ?? 0) ||
                zip(previousTarget,requested).contains(where: { abs($0-$1)>350 }) {
                unmatchedSince = now
                worstError = worst
            } else if let since = unmatchedSince, now.timeIntervalSince(since) >= 12 {
                return stop(.stalled)
            }
        }
        previousTarget = requested
        if regulator.thermalFloorActive { return .limited }
        return tracking ? .tracking : .responding
    }
}
