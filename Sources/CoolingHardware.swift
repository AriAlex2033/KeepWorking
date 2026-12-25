import Foundation
import IOKit

/// Apple Silicon SMC packet fields. The command ABI is not a public SDK contract.
/// Numeric key names and units: github.com/sebhildebrandt/macos-smc/blob/main/docs/smc-keys.md
/// This implementation uses fixed offsets instead of relying on Swift struct padding.
final class CoolingSMC {
    private let connection: io_connect_t
    private var formats = [String: (bytes: UInt32, type: UInt32)]()

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var port: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &port) == kIOReturnSuccess,
              port != IO_OBJECT_NULL else { return nil }
        connection = port
    }

    deinit { IOServiceClose(connection) }

    private static func fourCC(_ key: String) -> UInt32 {
        key.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func request(_ key: String, _ command: UInt8, size: UInt32 = 0, value: UInt32 = 0) -> [UInt8]? {
        guard key.utf8.count == 4, size <= 32 else { return nil }
        #if !COOLING_DAEMON
        guard command == 5 || command == 9 else { return nil }
        #endif
        var input = [UInt8](repeating: 0, count: 80)
        var output = input
        var bytes = output.count
        input.withUnsafeMutableBytes { raw -> Void in
            raw.storeBytes(of: Self.fourCC(key), toByteOffset: 0, as: UInt32.self)
            raw.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
            raw[42] = command
            raw.storeBytes(of: value, toByteOffset: 48, as: UInt32.self)
        }
        let result = input.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dst in
                IOConnectCallStructMethod(connection, 2, src.baseAddress, src.count, dst.baseAddress, &bytes)
            }
        }
        guard result == kIOReturnSuccess, bytes == 80, output[40] == 0, output[41] == 0 else { return nil }
        return output
    }

    private func format(_ key: String) -> (bytes: UInt32, type: UInt32)? {
        if let format = formats[key] { return format }
        guard let info = request(key, 9) else { return nil }
        let length = info.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: UInt32.self) }
        let tag = info.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 32, as: UInt32.self) }
        guard (1...32).contains(length) else { return nil }
        formats[key] = (length, tag)
        return (length, tag)
    }

    // Do not infer write compatibility from a numeric read. The same key
    // names have different representations on different Apple controllers.
    func matchesLocalLayout() -> Bool {
        func isType(_ key:String, _ length:UInt32, _ code:String) -> Bool {
            guard let meta = format(key) else { return false }
            return meta.bytes == length && meta.type == Self.fourCC(code)
        }
        guard isType("FNum", 1, "ui8 "), isType("Ftst", 1, "ui8 ") else { return false }
        return ["F0","F1"].allSatisfy { prefix in
            isType(prefix+"Md",1,"ui8 ") &&
            ["Tg","Ac","Mn","Mx"].allSatisfy { isType(prefix+$0,4,"flt ") }
        }
    }

    func number(_ key: String) -> Double? {
        guard let info = format(key), let data = request(key, 5, size: info.bytes) else { return nil }
        switch (info.type, info.bytes) {
        case (Self.fourCC("flt "), 4):
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 48, as: Float.self) }
            return value.isFinite ? Double(value) : nil
        case (Self.fourCC("ui8 "), 1), (Self.fourCC("flag"), 1):
            return Double(data[48])
        case (Self.fourCC("ui16"), 2):
            return Double(Int(data[48]) * 256 + Int(data[49]))
        case (Self.fourCC("fpe2"), 2):
            return Double(Int(data[48]) * 256 + Int(data[49])) / 4
        case (Self.fourCC("sp78"), 2):
            return Double(Int8(bitPattern: data[48])) + Double(data[49]) / 256
        default: return nil
        }
    }
}


struct CoolingSample {
    var captured = Date()
    var cpu: Double?
    var gpu: Double?
    var fanCount: Int?
    var speeds: [Int] = []
    var targets: [Int] = []
    var limits: [ClosedRange<Int>] = []
    var modes: [Int] = []
    var testMode: Int?
    var pressure: ProcessInfo.ThermalState = .nominal
    var localLayout = false

    func temperature(_ source: CoolingSource) -> Double? {
        switch source {
        case .cpu: return cpu
        case .gpu: return gpu
        case .hotspot, .average:
            guard let cpu, let gpu else { return nil }
            return source == .hotspot ? max(cpu, gpu) : (cpu + gpu) / 2
        }
    }

    func ready(at now: Date, guardedSession: Bool = false, allowHandoff: Bool = false) -> Bool {
        guard let n = fanCount, (1...2).contains(n),
              limits.count == n, modes.count == n, targets.count == n, speeds.count == n,
              testMode == 0 || (guardedSession && allowHandoff && testMode == 1),
              pressure == .nominal || pressure == .fair,
              let cpu, let gpu, (15...120).contains(cpu), (15...120).contains(gpu),
              guardedSession || max(cpu,gpu) < 95,
              speeds.allSatisfy({ (0...20000).contains($0) }),
              targets.allSatisfy({ (0...20000).contains($0) }),
              (0...4).contains(now.timeIntervalSince(captured)) else { return false }
        return limits.allSatisfy { $0.lowerBound > 0 && $0.upperBound <= 20000 && $0.upperBound > $0.lowerBound }
    }

    // The system can park either fan independently (3), including after wake.
    // Never infer ownership from RPM, or treat a missing lane as automatic.
    func automaticLane(_ lane: Int) -> Bool {
        guard modes.indices.contains(lane) else { return false }
        return modes[lane] == 0 || (localLayout && fanCount == 2 && modes[lane] == 3)
    }
    var automaticLanes: Bool {
        !modes.isEmpty && modes.count == fanCount && modes.indices.allSatisfy(automaticLane)
    }
    var free: Bool { testMode == 0 && automaticLanes }
}

enum CoolingCapability {
    /// The local build may perform a monitored test on this specific board.
    /// Passing this check is permission to try, never evidence of a successful
    /// write. The helper repeats it independently before touching a fan.
    static func candidate(_ ranges: [ClosedRange<Int>], machine: String = model, build: String = osBuild) -> Bool {
        machine == "Mac16,5" && build == "26B131" && ranges == [1350...5777,1350...5777]
    }
    static func eligible(_ sample: CoolingSample) -> Bool {
        sample.localLayout && sample.fanCount == 2 && candidate(sample.limits)
    }

    /// Only a signed release may include a verified combination. Model matching
    /// alone cannot establish the fan firmware protocol or its return-to-auto
    /// behavior. No combination has completed physical validation in this build.
    struct VerifiedBoard {
        let model: String
        let build: String
        let limits: [ClosedRange<Int>]
    }
    #if QUALIFIED_COOLING
    private static let verified = qualified
    #else
    private static let verified: [VerifiedBoard] = []
    #endif
    static let model = sysString("hw.model")
    static let osBuild = sysString("kern.osversion")
    private static func sysString(_ key: String) -> String {
        var n = 0
        guard sysctlbyname(key,nil,&n,nil,0) == 0, n > 1, n < 256 else { return "" }
        var data = [CChar](repeating: 0, count: n)
        guard sysctlbyname(key,&data,&n,nil,0) == 0, data.last == 0 else { return "" }
        return String(cString: data)
    }
    static func approved(_ limits: [ClosedRange<Int>]) -> Bool {
        guard !model.isEmpty, !osBuild.isEmpty, !limits.isEmpty else { return false }
        return verified.contains { $0.model == model && $0.build == osBuild && $0.limits == limits }
    }
}

/// Confined to a single queue. Never estimate readings from a model identifier.
final class CoolingReader {
    private(set) var smc: CoolingSMC?
    private var cpuSensors: [String]?
    private var gpuSensors: [String]?
    // TCMz is the die maximum, unlike TCMb, the die mean. On M4 Max
    // individual performance core keys may be gated at 40, near zero or nil.
    private static let cpuKeys = [
        "Tp01","Tp05","Tp09","Tp0D","Tp0H","Tp0L","Tp0P","Tp0T","Tp0X","Tp0b","Tp0f","Tp0j",
        "Tp1h","Tp1t","Tp1p","Tp1l","Tp04","Tp0C","Tp0K","Tp0V","Tp0Y","Tp0e","Tp0m","Tp0g",
        "Te04","Te05","Te09","Te0G","Te0H","Te0I","Te0P","Te0Q","Te0R","Te0S","Te0T"
    ]
    private static let gpuKeys = [
        "Tg05","Tg0D","Tg0L","Tg0T","Tg0f","Tg0j","Tg04","Tg0C","Tg0K","Tg0G","Tg0H",
        "Tg0S","Tg0X","Tg0y","Tg0z","Tg0d","Tg0e","Tg0k","Tg1U","Tg1V","Tg1k","Tg2Q","Tg2g"
    ]

    static func temperatureReading(_ value: Double?, aggregate: Bool = false) -> Double? {
        guard let value, (15...120).contains(value), aggregate || value != 40 else { return nil }
        return value
    }

    func reset() {
        smc = nil
        cpuSensors = nil
        gpuSensors = nil
    }

    func read() -> CoolingSample {
        var result = CoolingSample(pressure: ProcessInfo.processInfo.thermalState)
        if smc == nil { smc = CoolingSMC() }
        guard let smc else { return result }
        func readTeam(_ keys: [String]) -> Double? {
            keys.compactMap { Self.temperatureReading(smc.number($0)) }.max()
        }
        result.cpu = Self.temperatureReading(smc.number("TCMz"), aggregate: true)
        if result.cpu == nil {
            if cpuSensors == nil { cpuSensors = Self.cpuKeys.filter { smc.number($0) != nil } }
            result.cpu = readTeam(cpuSensors ?? [])
        }
        if gpuSensors == nil { gpuSensors = Self.gpuKeys.filter { smc.number($0) != nil } }
        result.gpu = readTeam(gpuSensors ?? [])
        if result.cpu == nil { cpuSensors = nil }
        if result.gpu == nil { gpuSensors = nil }

        func integer(_ key: String) -> Int? {
            guard let n = smc.number(key), (0...20000).contains(n) else { return nil }
            return Int(n.rounded())
        }
        guard let n = integer("FNum"), n <= 8 else {
            if result.cpu == nil && result.gpu == nil { reset() }
            return result
        }
        result.fanCount = n
        guard n > 0 else { return result }
        result.testMode = integer("Ftst")
        result.localLayout = n == 2 && smc.matchesLocalLayout()
        for i in 0..<n {
            let name = "F\(i)"
            // Only report contiguous lanes. Never mislabel the right fan as left
            // when a read on the first channel failed.
            if result.speeds.count == i, let rpm = integer(name+"Ac") { result.speeds.append(rpm) }
            if result.targets.count == i, let rpm = integer(name+"Tg") { result.targets.append(rpm) }
            if result.modes.count == i, let mode = integer(name+"Md") { result.modes.append(mode) }
            if result.limits.count == i, let lo = smc.number(name+"Mn"), let hi = smc.number(name+"Mx"),
               lo > 0, hi < 20001, lo.rounded(.up) < hi.rounded(.down) {
                result.limits.append(Int(lo.rounded(.up))...Int(hi.rounded(.down)))
            }
        }
        if result.limits.count != n { result.limits = [] }
        return result
    }
}


#if COOLING_DAEMON
extension CoolingSMC {
    /// Exactly two fields per fan. The shared helper's separate, journaled
    /// handoff below can only toggle one predefined flag on a verified board.
    /// No custom key or raw value can arrive from the client.
    private func setFanField(_ index: Int, mode: Bool, value: UInt32) -> Bool {
        guard (0...1).contains(index) else { return false }
        let key = "F\(index)" + (mode ? "Md" : "Tg")
        guard let fmt = format(key), fmt.bytes == (mode ? 1 : 4),
              fmt.type == Self.fourCC(mode ? "ui8 " : "flt ") else { return false }
        return request(key, 6, size: fmt.bytes, value: value) != nil
    }

    func changeMode(_ index: Int, manual: Bool) -> Bool {
        let mode: UInt32 = manual ? 1 : 0
        guard (0...1).contains(index) else { return false }
        let settling = manual && number("Ftst") == 1
        let acknowledged = setFanField(index, mode:true,value:mode)
        // The controller may acknowledge a mode before fresh reads expose it.
        // Never reissue a manual write while the first command is settling.
        for attempt in 0...(settling ? 40 : 16) {
            if attempt > 0 { Thread.sleep(forTimeInterval:0.05) }
            let current = number("F\(index)Md")
            if current == Double(mode) || (!manual && current == 3) { return true }
            if settling, !acknowledged, attempt == 22, current == 0,
               number("Ftst") == 1,
               ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue {
                _ = setFanField(index, mode:true,value:mode)
            }
        }
        return false
    }

    #if SHARED_CONTROL
    // No client-selected key, raw payload or unbounded loop. Either edge is
    // confirmed by readback. Yielding the lanes can take several heartbeats.
    func changeHandoff(_ enable: Bool) -> Bool {
        guard matchesLocalLayout(), number("Ftst") == (enable ? 0 : 1),
              ["F0Md","F1Md"].allSatisfy({ key in
                  guard let m = number(key) else { return false }
                  return m == 0 || m == 3
              }) else { return false }
        _ = request("Ftst", 6, size:1, value: enable ? 1 : 0)
        // On Mac16,5 the flag itself has ~1s readback latency. The lanes
        // settle independently, so even a successful read is not a grant.
        for i in 0...40 {
            if i > 0 { Thread.sleep(forTimeInterval:0.05) }
            if number("Ftst") == (enable ? 1 : 0) { return true }
        }
        return false
    }
    #endif

    func changeTarget(_ index: Int, rpm: Int) -> Bool {
        guard (0...1).contains(index), (1...20000).contains(rpm),
              let min = number("F\(index)Mn"), let max = number("F\(index)Mx"),
              Double(rpm) >= min, Double(rpm) <= max, number("F\(index)Md") == 1 else { return false }
        _ = setFanField(index, mode:false,value:Float(rpm).bitPattern)
        for attempt in 0...22 {
            if attempt > 0 { Thread.sleep(forTimeInterval:0.05) }
            guard number("F\(index)Md") == 1 else { return false }
            if let target=number("F\(index)Tg"), abs(target-Double(rpm))<0.51 { return true }
        }
        return false
    }
}
#endif
