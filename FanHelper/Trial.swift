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

    // A direct attempt on a parked fan may be rejected by firmware. Only
    // after a verified rollback, start the shared, recoverable handoff.
    private func apply(_ profile: CoolingProfile, at now: Date) -> CoolingReply? {
        let before = board.sample()
        // Either lane can change from 0 to 3 while a direct request is in
        // flight. beginHandoff re-samples and requires mode 3 after rollback.
        let direct = !regulator.active && !regulator.ownsHandoff && before.free
        if regulator.refresh(profile, now:now) { return nil }
        guard direct, regulator.failure == .modeDenied,
              regulator.beginHandoff(at:now) else { return stop(regulator.failure) }
        // The failed direct attempt, rollback and flag readback can take
        // several seconds. Start the motor deadline at the verified edge.
        handoffStarted = max(now, board.sample().captured)
        return .probing
    }

    // Firmware may take one or both lanes back during a long session.
    // Only retry a known automatic transition; never fight a foreign target,
    // a new diagnostic owner, or repeated thermal-policy takeovers.
    private func retryAutomatic(_ sample: CoolingSample, at now: Date) -> CoolingReply {
        let demand = regulator.lastDemand
        guard demand.count == 2, sample.modes.indices.allSatisfy({ i in
            sample.automaticLane(i) || (sample.modes[i] == 1 && sample.targets[i] == demand[i])
        }) else { return stop(.occupied) }
        reacquisitions.removeAll { now.timeIntervalSince($0) > 60 }
        guard reacquisitions.count < 2, sample.pressure == .nominal,
              (sample.temperature(.hotspot) ?? 120) < 95 else { return stop(.refused) }
        guard regulator.release(), board.sample().free else { return stop(.restoreFailed) }
        reacquisitions.append(now)
        qualified = false
        baseline = nil
        firstTest = nil
        trialProfile = nil
        unmatchedSince = nil
        worstError = nil
        previousTarget = []
        return .probing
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
        if let start = handoffStarted {
            let elapsed = now.timeIntervalSince(start)
            guard regulator.ownsHandoff, sample.testMode == 1, sample.automaticLanes,
                  (0..<18).contains(elapsed) else { return stop(.modeDenied) }
            guard sample.modes == [0,0] else {
                return elapsed < 9 ? .probing : stop(.modeDenied)
            }
            // Mode readback precedes target initialization and actual motor
            // startup. A write in that gap can be silently discarded. Give
            // the controller time to spin up without holding the service queue.
            // Seeing the first tachometer pulse isn't enough: on a cold
            // start firmware may still reject manual writes at 475 RPM.
            // Wait for both rotors to enter their normal operating range.
            let started = sample.limits.indices.allSatisfy { i in
                sample.speeds[i] * 10 >= sample.limits[i].lowerBound * 9
            }
            if !started { return elapsed < 16 ? .probing : stop(.stalled) }
            handoffStarted = nil
            if !qualified {
                // The controller can raise its targets while yielding. Rebase
                // the short upward probe on the latest readings.
                baseline = nil
            }
        }
        if regulator.active && (sample.modes.contains(3) || sample.modes.contains(0)) {
            return retryAutomatic(sample, at:now)
        }
        if !qualified {
            if baseline == nil {
                guard (sample.free && !regulator.pending) ||
                    (regulator.ownsHandoff && sample.testMode == 1 && sample.modes == [0,0])
                    else { return stop(.occupied) }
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
            if let reply = apply(probe, at:now) { return reply }
            guard elapsed >= 0.7, sample.modes == [1,1], sample.targets == requested else { return .probing }
            let moved = requested.indices.allSatisfy { i in
                let rpm = sample.speeds[i], initial = original.speeds[i], target = requested[i]
                if initial+130 >= target { return abs(rpm-target) <= max(100,target/20) }
                return rpm >= initial + 110
            }
            guard moved else { return .probing }
            if regulator.ownsHandoff && testOnly == false {
                // Dropping the shared flag here parks both motors between
                // the verification and the requested profile. Confirm that
                // both lanes can be returned, then reuse the same session.
                guard regulator.release(keepHandoffForProfile:true) else { return stop(.restoreFailed) }
                qualified = true
                handoffStarted = now
                return .probing
            }
            guard regulator.release() else { return stop(.restoreFailed) }
            let automatic = board.sample()
            guard valid(automatic,at:now), automatic.free else { return stop(.restoreFailed) }
            qualified = true
            if testOnly == true { return stop(.testPassed) }
        }
        guard let profile = intent else { return stop(.rejected) }
        if let reply = apply(profile, at:now) { return reply }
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
