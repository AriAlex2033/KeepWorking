import Foundation
import CoreGraphics
import IOKit
import Darwin

struct PanelSnapshot: Equatable {
    let onlineBuiltIn: CGDirectDisplayID?
    let onlineExternal: Bool
    let hasAwakeBuiltIn: Bool
    // Distinguish a sleeping but still connected external monitor from an
    // awake secondary display that can safely support a panel transaction.
    let externalCount: Int
    let activeBuiltIn: Bool
    init(onlineBuiltIn: CGDirectDisplayID?, onlineExternal: Bool, hasAwakeBuiltIn: Bool,
         externalCount: Int? = nil, activeBuiltIn: Bool? = nil) {
        self.onlineBuiltIn = onlineBuiltIn
        self.onlineExternal = onlineExternal
        self.hasAwakeBuiltIn = hasAwakeBuiltIn
        self.externalCount = externalCount ?? (onlineExternal ? 1 : 0)
        self.activeBuiltIn = activeBuiltIn ?? hasAwakeBuiltIn
    }
}

/// Best-effort, process-scoped support for a panel already identified while online.
/// The caller owns the session's target selection and subsequent state verification.
/// No offline display enumeration, guessed IDs, display modes, origins, or saved defaults.
enum PanelDriver {
    private typealias ConfigureEnabled = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> Int32

    private struct MonitorProduct: Hashable {
        let vendor: UInt32
        let model: UInt32
    }

    private struct Identity: Equatable {
        let product: MonitorProduct
        let serial: UInt32
    }

    // These handles remain open for the process lifetime: the function pointer must
    // never outlive the loaded framework. Loading does not change display state.
    private static let frameworkHandles: [UnsafeMutableRawPointer] = [
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    ].compactMap { (path: String) in dlopen(path, RTLD_LAZY | RTLD_LOCAL) }

    private static let configureEnabled: ConfigureEnabled? = {
        for handle in frameworkHandles {
            for symbol in ["CGSConfigureDisplayEnabled", "SLSConfigureDisplayEnabled"] {
                if let address = dlsym(handle, symbol) {
                    return unsafeBitCast(address, to: ConfigureEnabled.self)
                }
            }
        }
        return nil
    }()

    // Provenance only; the controller still decides which captured ID to use.
    // Thread confinement also prevents overlapping transactions and identity reads.
    private static var observedBuiltIns: [CGDirectDisplayID: Identity] = [:]

    static var canConfigure: Bool { configureEnabled != nil }

    static func snapshot() -> PanelSnapshot? {
        guard Thread.isMainThread, let online = onlineDisplays() else { return nil }
        let builtIns = online.filter {
            CGDisplayIsBuiltin($0) != 0 && hasPixels($0) && identity($0) != nil
        }

        // A portable has one physical panel. Ambiguity is a reason to decline;
        // never select the first of several plausible built-in/phantom IDs.
        let panel = builtIns.count == 1 ? builtIns[0] : nil
        if let panel = panel, let current = identity(panel) {
            observedBuiltIns[panel] = current
        }
        for id in online where CGDisplayIsBuiltin(id) == 0 {
            observedBuiltIns.removeValue(forKey: id)
        }
        let products = physicalMonitorProducts()
        let physicalExternals = online.filter { id in
            guard CGDisplayIsBuiltin(id) == 0, let current = identity(id) else { return false }
            return products.contains(current.product)
        }
        return PanelSnapshot(
            onlineBuiltIn: panel,
            onlineExternal: physicalExternals.contains { isAwakeAndVisible($0) },
            hasAwakeBuiltIn: panel.map { isAwakeAndVisible($0) } ?? false,
            externalCount: physicalExternals.count,
            activeBuiltIn: panel.map { CGDisplayIsActive($0) != 0 } ?? false
        )
    }

    /// True means WindowServer accepted the transaction, not proof of backlight.
    /// The caller must observe a later snapshot before reporting that the panel lit.
    static func enable(_ id: CGDirectDisplayID) -> Bool { setEnabled(id, true) }

    /// Only disables a known built-in panel while the lid is still closed and
    /// a separately connected, awake physical external display remains available.
    static func disable(_ id: CGDirectDisplayID) -> Bool { setEnabled(id, false) }

    private static func setEnabled(_ id: CGDirectDisplayID, _ enabled: Bool) -> Bool {
        guard Thread.isMainThread, let configure = configureEnabled,
              validTarget(id), lidIsClosed() == true,
              hasUsableExternal(excluding: id) else { return false }

        // Idempotent calls do not open a transaction. Do not use an "asleep"
        // result alone to disable a panel: it can merely be ordinary display sleep.
        if enabled && CGDisplayIsOnline(id) != 0 && isAwakeAndVisible(id) { return true }
        if !enabled && CGDisplayIsOnline(id) == 0 { return true }

        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success,
              let configuration = configuration else { return false }

        func cancel() -> Bool {
            let result = CGCancelDisplayConfiguration(configuration)
            if result != .success {
                NSLog("LidStay: cancelling panel transaction failed (%d)", result.rawValue)
            }
            return false
        }

        guard configure(configuration, id, enabled) == CGError.success.rawValue else { return cancel() }

        // Re-read immediately before committing. An unplug or lid opening while
        // preparing the transaction must not leave the user without a usable screen.
        guard validTarget(id), lidIsClosed() == true,
              hasUsableExternal(excluding: id) else { return cancel() }

        // The public transaction API documents restoration at process exit for
        // forAppOnly. No permanent or login-session display configuration is saved.
        // Complete invalidates the configuration even on failure; do not cancel it.
        let result = CGCompleteDisplayConfiguration(configuration, .forAppOnly)
        return result == .success
    }

    private static func validTarget(_ id: CGDirectDisplayID) -> Bool {
        guard id != kCGNullDirectDisplay,
              let captured = observedBuiltIns[id],
              CGDisplayIsBuiltin(id) != 0,
              let current = identity(id) else { return false }
        return captured == current
    }

    private static func identity(_ id: CGDirectDisplayID) -> Identity? {
        let vendor = CGDisplayVendorNumber(id)
        let model = CGDisplayModelNumber(id)
        guard vendor != 0, model != 0 else { return nil }
        return Identity(product: MonitorProduct(vendor: vendor, model: model), serial: CGDisplaySerialNumber(id))
    }

    private static func hasPixels(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayPixelsWide(id) > 0 && CGDisplayPixelsHigh(id) > 0
    }

    private static func isAwakeAndVisible(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayIsOnline(id) != 0 && CGDisplayIsAsleep(id) == 0 && hasPixels(id) &&
            (CGDisplayIsActive(id) != 0 || CGDisplayIsInMirrorSet(id) != 0)
    }

    private static func onlineDisplays() -> [CGDirectDisplayID]? {
        // Read only the public online list. Retry a growing list rather than
        // silently accepting a truncated topology during a hot-plug event.
        var capacity: UInt32 = 16
        while capacity <= 256 {
            var values = [CGDirectDisplayID](repeating: 0, count: Int(capacity))
            var count: UInt32 = 0
            guard CGGetOnlineDisplayList(capacity, &values, &count) == .success else { return nil }
            if count < capacity {
                let result = Array(values.prefix(Int(count)))
                guard !result.isEmpty, !result.contains(kCGNullDirectDisplay),
                      Set(result).count == result.count else { return nil }
                return result
            }
            capacity *= 2
        }
        return nil
    }

    private static func hasUsableExternal(excluding id: CGDirectDisplayID) -> Bool {
        guard let online = onlineDisplays() else { return false }
        let products = physicalMonitorProducts()
        return online.contains { $0 != id && isUsableExternal($0, products: products) }
    }

    private static func isUsableExternal(_ id: CGDirectDisplayID, products: Set<MonitorProduct>) -> Bool {
        guard CGDisplayIsBuiltin(id) == 0, isAwakeAndVisible(id), let current = identity(id) else { return false }
        // Vendor/model alone can be supplied by virtual-display apps. Require a
        // matching physical framebuffer or IODisplayConnect product in IOKit.
        // Unknown/virtual/remote-only topology is intentionally not sufficient.
        return products.contains(current.product)
    }

    private static func physicalMonitorProducts() -> Set<MonitorProduct> {
        var result = Set<MonitorProduct>()
        func add(vendor: Any?, model: Any?) {
            guard let vendor = (vendor as? NSNumber)?.uint32Value,
                  let model = (model as? NSNumber)?.uint32Value,
                  vendor != 0, model != 0 else { return }
            result.insert(MonitorProduct(vendor: vendor, model: model))
        }
        for serviceClass in ["IOMobileFramebuffer", "IODisplayConnect"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(serviceClass), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                if serviceClass == "IOMobileFramebuffer" {
                    let object = IORegistryEntryCreateCFProperty(service, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                    if let attributes = object as? [String: Any],
                       let product = attributes["ProductAttributes"] as? [String: Any] {
                        add(vendor: product["LegacyManufacturerID"], model: product["ProductID"])
                    }
                } else {
                    let vendor = IORegistryEntryCreateCFProperty(service, "DisplayVendorID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                    let model = IORegistryEntryCreateCFProperty(service, "DisplayProductID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                    add(vendor: vendor, model: model)
                }
            }
        }
        return result
    }

    static func lidIsClosed() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return (value as? NSNumber)?.boolValue
    }
}
