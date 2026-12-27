import Foundation

final class Board: CoolingDevice {
    private let reader = CoolingReader()
    private let local:Bool
    init(local:Bool = false) { self.local = local }
    #if SHARED_CONTROL
    // Only the signed, journaled service can hold this board for a session.
    var requiresHandoff: Bool { local }
    #endif
    func sample() -> CoolingSample { reader.read() }
    func verified(_ ranges: [ClosedRange<Int>]) -> Bool {
        if local {
            let fresh = reader.read()
            return fresh.limits == ranges && CoolingCapability.eligible(fresh)
        }
        return CoolingCapability.approved(ranges)
    }
    func waitForAutomatic(_ lease:CoolingLease) -> Bool {
        guard local else { return true }
        var stable=0, retried=Set<Int>()
        // Use new connections to avoid mistaking cached data for a handoff.
        // A late write from the tested transaction merits a single undo.
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval:0.15)
            let current=CoolingReader().read()
            guard current.fanCount == 2, current.limits == lease.limits,
                  current.modes.count == 2, current.targets.count == 2,
                  current.testMode == 0 else { return false }
            if current.free {
                stable += 1
                if stable >= 6 { return true }
                continue
            }
            stable = 0
            for i in 0..<2 where current.modes[i]==1 {
                guard !retried.contains(i), current.targets[i]==lease.original[i] ||
                        current.targets[i]==lease.requested[i] else { return false }
                retried.insert(i)
                _ = manual(i,false)
            }
        }
        return false
    }
    func manual(_ lane: Int, _ enabled: Bool) -> Bool {
        if enabled {
            let fresh = reader.read()
            guard fresh.automaticLane(lane), fresh.pressure.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return false }
        }
        return reader.smc?.changeMode(lane, manual: enabled) == true
    }
    #if SHARED_CONTROL
    func handoff(_ enable: Bool) -> Bool {
        let fresh = reader.read()
        guard local, CoolingCapability.eligible(fresh), fresh.automaticLanes,
              !enable || (fresh.free && fresh.ready(at:Date(), guardedSession:true))
              else { return false }
        return reader.smc?.changeHandoff(enable) == true
    }
    #endif
    func set(_ lane: Int, rpm: Int) -> Bool {
        reader.smc?.changeTarget(lane, rpm: rpm) == true
    }
}

final class Journal: CoolingJournal {
    // Root-owned directory. This marker also makes launchd restart an
    // interrupted lease. Do not reapply stale manual state on another boot.
    private let path:URL
    init(local:Bool = false) {
        path = URL(fileURLWithPath:local ? CoolingWire.pending : "/private/var/run/local.ari.LidStay.Cooling.pending")
    }
    var pending: Bool { FileManager.default.fileExists(atPath: path.path) }
    func read() -> CoolingLease? {
        guard let data = try? Data(contentsOf: path), data.count < 1024 else { return nil }
        return try? JSONDecoder().decode(CoolingLease.self, from: data)
    }
    func write(_ claim: CoolingLease) -> Bool {
        do {
            try JSONEncoder().encode(claim).write(to: path, options: .atomic)
            return read() == claim
        } catch { return false }
    }
    func clear() -> Bool {
        do { try FileManager.default.removeItem(at: path); return !pending }
        catch { return false }
    }
}

