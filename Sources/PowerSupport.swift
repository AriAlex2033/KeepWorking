import Foundation
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

enum KeepAwakePhase: Equatable {
    case off, starting, on, stopping, recoveryRequired, failed
}

enum CommandText {
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    static func sleepDisabled(in text: String) -> Bool? {
        var result: Bool?
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.first == "SleepDisabled" else { continue }
            guard result == nil, parts.count == 2, ["0", "1"].contains(parts[1]) else { return nil }
            result = parts[1] == "1"
        }
        return result
    }
}

struct PowerSnapshot: Equatable {
    let sleepDisabled: Bool?
    let lidClosed: Bool?
    let onBattery: Bool
    let batteryPercent: Int?
    var powerSourceKnown = true

    static func read() -> PowerSnapshot {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        func property(_ name: String) -> Bool? {
            guard service != 0,
                  let object = IORegistryEntryCreateCFProperty(service, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
            return (object as? NSNumber)?.boolValue
        }
        let disabled = property("SleepDisabled")
        let lid = property("AppleClamshellState")
        if service != 0 { IOObjectRelease(service) }
        var knownSource = false
        var battery = false
        var percent: Int?
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                let sourceName = description[kIOPSPowerSourceStateKey] as? String
                knownSource = sourceName == kIOPSBatteryPowerValue || sourceName == kIOPSACPowerValue
                battery = sourceName == kIOPSBatteryPowerValue
                if let current = description[kIOPSCurrentCapacityKey] as? Int,
                   let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 {
                    percent = max(0, min(100, Int((Double(current) / Double(maximum) * 100).rounded())))
                }
            }
        }
        return PowerSnapshot(sleepDisabled: disabled, lidClosed: lid, onBattery: battery, batteryPercent: percent, powerSourceKnown: knownSource)
    }
}

/// Keep idle-system and idle-display assertions strictly independent.  The
/// optional one-shot wake is only for a user's explicit request on an unlocked
/// desktop, never for timer checks, unlocks, retries, or topology changes.
final class AwakeAssertions {
    struct Backend {
        let acquire: (_ display: Bool) throws -> IOPMAssertionID
        let valid: (_ id: IOPMAssertionID) -> Bool
        let release: (_ id: IOPMAssertionID) -> Void
        let wake: () -> IOPMAssertionID

        static let system = Backend(acquire: { display in
            var identifier: IOPMAssertionID = 0
            let type = display ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
            let reason = display ? "Keep Working · Display" : "Keep Working · System"
            let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &identifier)
            guard result == kIOReturnSuccess, identifier != 0 else {
                throw NSError(domain: "LidStay.IOKit", code: Int(result))
            }
            return identifier
        }, valid: { id in
            guard let info = IOPMAssertionCopyProperties(id)?.takeRetainedValue() as? [String: Any],
                  let level = info[kIOPMAssertionLevelKey] as? NSNumber else { return false }
            return level.intValue == kIOPMAssertionLevelOn
        }, release: { id in
            _ = IOPMAssertionRelease(id)
        }, wake: {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionDeclareUserActivity("Keep Working · Display on" as CFString, kIOPMUserActiveLocal, &id)
            return result == kIOReturnSuccess ? id : 0
        })
    }

    private let backend: Backend
    private var systemID: IOPMAssertionID = 0
    private var displayID: IOPMAssertionID = 0
    private var activityID: IOPMAssertionID = 0
    var holdsSystem: Bool { systemID != 0 && backend.valid(systemID) }
    var holdsDisplay: Bool { displayID != 0 && backend.valid(displayID) }

    init(backend: Backend = .system) { self.backend = backend }

    private func acquireVerified(display: Bool) throws -> IOPMAssertionID {
        let id = try backend.acquire(display)
        guard id != 0, backend.valid(id) else {
            if id != 0 { backend.release(id) }
            throw NSError(domain: "LidStay.IOKit.Unconfirmed", code: 1)
        }
        return id
    }

    func setSystem(_ enabled: Bool) throws {
        if !enabled { releaseSystem() }
        else if !holdsSystem {
            releaseSystem()
            systemID = try acquireVerified(display: false)
        }
    }

    func setDisplay(_ enabled: Bool, wake: Bool = false) throws {
        if !enabled { releaseDisplay() }
        else if !holdsDisplay {
            releaseDisplay()
            displayID = try acquireVerified(display: true)
            if wake { activityID = backend.wake() }
        }
    }

    func releaseDisplay() {
        if activityID != 0 { backend.release(activityID); activityID = 0 }
        if displayID != 0 { backend.release(displayID); displayID = 0 }
    }

    func releaseSystem() {
        if systemID != 0 { backend.release(systemID); systemID = 0 }
    }

    func release() {
        releaseDisplay()
        releaseSystem()
    }

    deinit { release() }
}
