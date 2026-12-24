import Foundation

/// The production instance exists only inside the restricted fan helper.
/// Tests use a synthetic board, synthetic time and an in-memory journal.
protocol CoolingDevice: AnyObject {
    func sample() -> CoolingSample
    func verified(_ ranges: [ClosedRange<Int>]) -> Bool
    func manual(_ lane: Int, _ enabled: Bool) -> Bool
    func set(_ lane: Int, rpm: Int) -> Bool
    func waitForAutomatic(_ lease:CoolingLease) -> Bool
}

extension CoolingDevice {
    func waitForAutomatic(_ lease:CoolingLease) -> Bool { sample().free }
}

struct CoolingLease: Codable, Equatable {
    let limits: [ClosedRange<Int>]
    let original: [Int]
    let requested: [Int]
}

protocol CoolingJournal: AnyObject {
    var pending: Bool { get }
    func read() -> CoolingLease?
    func write(_ claim: CoolingLease) -> Bool
    func clear() -> Bool
}

final class CoolingRegulator {
    private let hardware: CoolingDevice
    private let journal: CoolingJournal
    private let guardedSession: Bool
    private(set) var thermalFloorActive = false
    private(set) var lastDemand: [Int] = []
    private(set) var failure: CoolingReply = .refused
    private var sinceLow = [Int:Date]()
    private var lastUpdate: Date?
    private var previous: [Int]?
    private var attempted = Set<Int>()
    var pending: Bool { journal.pending }
    var active: Bool { lastUpdate != nil }

    init(_ hardware: CoolingDevice, _ journal: CoolingJournal, guardedSession: Bool = false) {
        self.guardedSession = guardedSession
        self.hardware = hardware
        self.journal = journal
    }

    @discardableResult
    func release() -> Bool {
        lastUpdate = nil
        let touched = attempted
        attempted.removeAll()
        thermalFloorActive = false
        lastDemand = []
        previous = nil
        sinceLow.removeAll()
        guard journal.pending else { return true }
        guard let lease = journal.read(), hardware.verified(lease.limits) else { return false }
        let current = hardware.sample()
        let n = lease.limits.count
        guard current.fanCount == n, n > 0, n <= 2, current.limits == lease.limits,
              current.modes.count == n, current.targets.count == n,
              current.testMode == 0,
              lease.original.count == n, lease.requested.count == n else { return false }
        var otherOwner = false
        for i in 0..<n {
            if current.modes[i] == 0 {
                // The first read after a mode command may still show automatic.
                // Explicitly undo every attempted manual write, even in that gap.
                if guardedSession && touched.contains(i) {
                    _ = hardware.manual(i,false)
                }
                continue
            }
            // A different target indicates a takeover. Never fight another
            // controller, even when recovering an interrupted transaction.
            guard current.modes[i] == 1,
                  current.targets[i] == lease.requested[i] || current.targets[i] == lease.original[i] else {
                otherOwner = true
                continue
            }
            _ = hardware.manual(i, false)
        }
        if guardedSession && !otherOwner && !hardware.waitForAutomatic(lease) { return false }
        let check = hardware.sample()
        guard check.modes.count == n, check.testMode == 0 else { return false }
        for i in 0..<n where check.modes[i] != 0 {
            // Keep the marker if *our* release failed so launchd will retry.
            if check.modes[i] == current.modes[i] && check.targets.indices.contains(i) &&
                (check.targets[i] == lease.requested[i] || check.targets[i] == lease.original[i]) { return false }
            otherOwner = true
        }
        return journal.clear() && !otherOwner
    }

    private func reject(_ reason: CoolingReply = .refused) -> Bool {
        failure = release() ? reason : .restoreFailed
        return false
    }

    /// A fresh hardware sample is mandatory even for a fixed speed or full
    /// speed request. The client's display readings cannot grant authority.
    func refresh(_ profile: CoolingProfile, now: Date) -> Bool {
        failure = .refused
        let sample = hardware.sample()
        let checkedAt = max(now, sample.captured)
        guard profile.wellFormed, hardware.verified(sample.limits),
              !guardedSession || sample.localLayout,
              sample.ready(at: checkedAt, guardedSession:guardedSession), let temperature = sample.temperature(profile.source),
              let hotspot = sample.temperature(.hotspot) else { return reject(.sensors) }
        guard var demand = profile.requested(at: temperature, ranges: sample.limits) else { return reject(.rejected) }
        thermalFloorActive = false
        if guardedSession {
            // A custom curve using a cooler sensor cannot undercut the hot
            // die. Increase immediately and never smooth an increase away.
            let fraction = min(1.0,max(0.0,(hotspot-82.0)/13.0))
            for i in demand.indices {
                let range = sample.limits[i]
                let floor = range.lowerBound + Int(ceil(fraction * Double(range.upperBound - range.lowerBound)))
                if demand[i] < floor {
                    demand[i] = floor
                    thermalFloorActive = true
                }
            }
        }
        if let previous, let lastUpdate {
            let elapsed = now.timeIntervalSince(lastUpdate)
            guard (0..<5).contains(elapsed), sample.modes.allSatisfy({ $0 == 1 }),
                  sample.targets == previous, sample.limits == journal.read()?.limits else { return reject() }
            for i in demand.indices where profile.mode == .curve {
                demand[i] = profile.response.limitingDrop(from: previous[i], to: demand[i], over: elapsed)
            }
        } else {
            guard sample.free, !journal.pending else { failure = .occupied; return false }
        }
        // A stale/stalled rotor must cause a return to automatic cooling.
        for i in demand.indices {
            if let previous, sample.speeds[i] < Int(Double(previous[i]) * 0.70) {
                let low = sinceLow[i] ?? now
                sinceLow[i] = low
                if now.timeIntervalSince(low) >= 10 { return reject(.stalled) }
            } else { sinceLow[i] = nil }
        }
        if previous != demand {
            let claim = CoolingLease(limits:sample.limits,original:sample.targets,requested:demand)
            guard journal.write(claim) else { return reject(.recordFailed) }
            for i in demand.indices {
                if previous == nil { attempted.insert(i) }
                if previous == nil && !hardware.manual(i, true) {
                    return reject(.modeDenied)
                }
                if previous?[i] != demand[i] && !hardware.set(i, rpm: demand[i]) { return reject(.targetDenied) }
            }
            let confirm = hardware.sample()
            guard confirm.ready(at:max(now,confirm.captured),guardedSession:guardedSession),
                  !guardedSession || confirm.localLayout,
                  confirm.limits == sample.limits, confirm.targets == demand,
                  confirm.modes.allSatisfy({ $0 == 1 }) else { return reject() }
            // Drop the pre-change fallback as soon as readback succeeds.
            guard journal.write(.init(limits:sample.limits, original:demand, requested:demand)) else { return reject(.recordFailed) }
        }
        lastDemand = demand
        previous = demand
        lastUpdate = now
        return true
    }

    /// Expire on a missing heartbeat or wall-clock jump. Recovery also runs
    /// if the launch daemon restarted with no client and a pending lease.
    func watchdog(now: Date, pressure: ProcessInfo.ThermalState) {
        guard let lastUpdate else { if journal.pending { release() }; return }
        if !(0..<5).contains(now.timeIntervalSince(lastUpdate)) ||
            pressure.rawValue >= ProcessInfo.ThermalState.serious.rawValue { release() }
    }
}
