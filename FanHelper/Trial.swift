import Foundation

/// One signed fan session. A user-requested test and a live profile have
/// separate paths. Normal control verifies the user's actual targets in place.
final class CoolingTrial {
    let regulator: CoolingRegulator
    private let board: CoolingDevice
    private var baseline: CoolingSample?
    private var firstTest: Date?
    private var trialProfile: CoolingProfile?
    private var testOnly: Bool?
    private var repairStarted: Date?
    private var closed = false
    private var unmatchedSince: Date?
    private var lastHeartbeat: Date?
    private var worstError: Int?
    private var previousTarget: [Int] = []
    private var handoffStarted: Date?
    private var reacquisitions: [Date] = []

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
            && s.ready(at:max(now,s.captured),guardedSession:true,allowHandoff:regulator.ownsHandoff)
    }


    private func mayResume(_ s: CoolingSample) -> Bool {
        s.pressure == .nominal && (s.temperature(.hotspot) ?? 120) < 95
    }

    // Select a route once, before writing any target. A warm pair can
    // otherwise fall back to parked mode as soon as macOS sees a cool die.
    private func start(_ sample: CoolingSample, at now: Date) -> CoolingReply? {
        guard sample.free, !regulator.pending else { return stop(.occupied) }
        guard board.requiresHandoff else { return nil }
        guard regulator.beginHandoff(at:now) else { return stop(regulator.failure) }
        handoffStarted = max(now,board.sample().captured)
        return waiting
    }

    private var waiting: CoolingReply {
        if testOnly == true { return .probing }
        return repairStarted == nil ? .starting : .resuming
    }

    // Mode 0 can precede actual rotation by seconds. Never send a speculative
    // low target to a stopped fan, or a series of writes during spin-up.
    private func readyToWrite(_ sample: CoolingSample, since start:Date, at now:Date) -> CoolingReply? {
        let elapsed = now.timeIntervalSince(start)
        guard (0..<18).contains(elapsed) else { return stop(.modeDenied) }
        if sample.modes.contains(3) { return elapsed < 9 ? waiting : stop(.modeDenied) }
        if sample.limits.indices.contains(where: { i in
            sample.automaticLane(i) && sample.speeds[i] * 10 < sample.limits[i].lowerBound * 9
        }) { return elapsed < 16 ? waiting : stop(.stalled) }
        return nil
    }

    // Retain a still-controlled fan, the current profile and its curve
    // smoothing history. Never start a test or reset the other fan.
    private func prepareRepair(_ sample: CoolingSample, at now: Date) -> CoolingReply? {
        guard testOnly == false, mayResume(sample) else { return stop(.refused) }
        if repairStarted == nil {
            reacquisitions.removeAll { now.timeIntervalSince($0) > 60 }
            guard reacquisitions.count < 2 else { return stop(.refused) }
            reacquisitions.append(now)
            repairStarted = now
        }
        if regulator.ownsHandoff && sample.testMode == 0 {
            // Firmware dropped the entire lease. Only a verified automatic
            // pair can be claimed again. No manual writes during this gap.
            guard sample.free else { return stop(.occupied) }
            guard regulator.release() else { return stop(.restoreFailed) }
            return start(board.sample(),at:now)
        }
        guard regulator.canResume(sample,at:now) else { return stop(.occupied) }
        if regulator.ownsHandoff, let since = repairStarted {
            if let reply = readyToWrite(sample,since:since,at:now) {
                if reply == .resuming && !regulator.awaitRotation(sample,at:now) { return stop(.refused) }
                return reply
            }
        }
        return nil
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
        if let since = handoffStarted {
            guard regulator.ownsHandoff, sample.testMode == 1, sample.automaticLanes else {
                return stop(.occupied)
            }
            if repairStarted != nil && !mayResume(sample) { return stop(.refused) }
            if let reply = readyToWrite(sample,since:since,at:now) { return reply }
            handoffStarted = nil
        } else if !regulator.active {
            if let reply = start(sample,at:now) { return reply }
        } else if repairStarted != nil || sample.modes != [1,1] || (regulator.ownsHandoff && sample.testMode != 1) {
            if let reply = prepareRepair(sample,at:now) { return reply }
        }

        guard let profile = intent else { return checkFans(sample,at:now) }
        let repairing = regulator.active && repairStarted != nil
        guard regulator.refresh(profile,now:now,resuming:repairing) else { return stop(regulator.failure) }
        repairStarted = nil
        return observe(at:now)
    }

    /// Only the explicit Test Fans button can enter this routine.
    private func checkFans(_ sample:CoolingSample, at now:Date) -> CoolingReply {
        if baseline == nil {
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
        let requested = regulator.lastDemand
        guard regulator.refresh(probe,now:now) else { return stop(regulator.failure) }
        guard elapsed >= 0.7, sample.modes == [1,1], sample.targets == requested else { return .probing }
        let moved = requested.indices.allSatisfy { i in
            let rpm = sample.speeds[i], initial = original.speeds[i], target = requested[i]
            if initial+130 >= target { return abs(rpm-target) <= max(100,target/20) }
            return rpm >= initial + 110
        }
        return moved ? stop(.testPassed) : .probing
    }

    private func observe(at now:Date) -> CoolingReply {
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
