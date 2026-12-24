import Foundation
import IOKit

/// Read exactly one public registry property, never scan or persist device identifiers.
enum SupplementalReadings {
    private static func dictionary(_ serviceName:String,_ property:String) -> [String:Any]? {
        let port = IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching(serviceName))
        guard port != 0 else { return nil }
        defer { IOObjectRelease(port) }
        return IORegistryEntryCreateCFProperty(port,property as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? [String:Any]
    }
    static func gpu() -> Double? {
        let raw = dictionary("IOAccelerator","PerformanceStatistics")
        return gpuPercent(raw?["Device Utilization %"] as? NSNumber)
    }
    static func gpuPercent(_ raw:NSNumber?) -> Double? {
        guard let value = raw?.doubleValue, (0...100).contains(value) else { return nil }
        return value
    }
    static func watts() -> Double? {
        guard let data = dictionary("AppleSmartBattery","PowerTelemetryData") else { return nil }
        return systemLoad(data["SystemLoad"] as? NSNumber)
    }
    static func systemLoad(_ raw:NSNumber?) -> Double? {
        guard let value = raw?.doubleValue, value > 0, value <= 400_000 else { return nil }
        return value/1000
    }
}
