import Foundation
import CoreGraphics
import IOKit
import IOKit.hid

/// Owned separately from panel reconnection. Holding a request is observable;
/// the physical backlight is not. Never equate those two facts.
final class PanelProtection {
    struct Request {
        var active: () -> Bool
        var invalidate: () -> Void
    }
    private let acquire: (CGDirectDisplayID) -> Request?
    private var target: CGDirectDisplayID?
    private var current: Request?
    private var retry: TimeInterval = 0
    private(set) var isHeld = false

    static var supported: Bool {
        #if KW_PANEL_HOLD
        return KWPanelHoldSupported()
        #else
        return false
        #endif
    }

    static func systemRequest(_ id: CGDirectDisplayID) -> Request? {
        #if KW_PANEL_HOLD
        guard let handle = KWAcquirePanelHold(id) else { return nil }
        return Request(active: { KWPanelHoldActive(handle) }, invalidate: { KWReleasePanelHold(handle) })
        #else
        return nil
        #endif
    }

    init(acquire: @escaping (CGDirectDisplayID) -> Request? = PanelProtection.systemRequest) {
        self.acquire = acquire
    }

    func update(_ snapshot: PanelSnapshot?, open: Bool?, requested: Bool, now: TimeInterval) {
        guard requested else { reset(); return }
        // The original single-panel policy is SleepDisabled plus the two
        // idle assertions. Only use the optional display-specific request
        // with an external monitor. Never drop a live request just because
        // the display list is incomplete during a lid transition.
        if open == true, let panel = snapshot, panel.externalCount == 0, panel.hasAwakeBuiltIn {
            reset()
            return
        }
        if let id = snapshot?.onlineBuiltIn, let target, target != id { reset() }
        if let current {
            if current.active() { return }
            reset()
        }
        // Do not acquire on an already offline panel or later wake a sleeping one.
        // Keep the existing request across the short topology gap during closure.
        guard open == true, now >= retry, let panel = snapshot, panel.externalCount > 0, panel.activeBuiltIn,
              panel.hasAwakeBuiltIn, let id = panel.onlineBuiltIn else { return }
        retry = now + 30
        guard let request = acquire(id) else { return }
        guard request.active() else { request.invalidate(); return }
        current = request
        target = id
        isHeld = true
    }

    func reset() {
        let old = current
        current = nil
        target = nil
        retry = 0
        isHeld = false
        old?.invalidate()
    }
    deinit { reset() }
}

/// The angle is only a hint for when to sample the real lid switch more
/// closely. A partially closed lid is never permission to change a display.
struct LidApproach {
    private var lastAngle: Int?
    private var previousTime: TimeInterval?
    private var fastUntil: TimeInterval = 0
    private var edgeUntil: TimeInterval = 0
    private var lastEdge: TimeInterval = -.infinity

    static func angle(_ report: [UInt8]) -> Int? {
        guard report.count >= 3, report[0] == 1 else { return nil }
        let degrees = Int(report[1]) | Int(report[2]) << 8
        return (0...180).contains(degrees) ? degrees : nil
    }

    mutating func observe(_ angle: Int, at now: TimeInterval) {
        guard (0...180).contains(angle) else { return }
        defer { lastAngle = angle; previousTime = now }
        if let previousTime, now - previousTime > 1 { lastAngle = nil }
        guard let lastAngle else { return }
        if angle > lastAngle + 2 || angle > 75 {
            fastUntil = 0
            edgeUntil = 0
            if angle > 45 { lastEdge = -.infinity }
        }
        if angle < lastAngle, angle <= 75 { fastUntil = now + 0.5 }
        if angle < lastAngle, angle <= 32, now - lastEdge > 1.2 {
            edgeUntil = now + 0.65
            lastEdge = now
        }
    }
    func nearClosing(_ now: TimeInterval) -> Bool { now < edgeUntil }
    func nextAngleInterval(_ now: TimeInterval) -> Double {
        now < fastUntil ? 0.030 : 0.155
    }
}

/// Reads a feature report from Apple's own angle sensor only. No HID input
/// subscriptions, keyboard/mouse access, device writes, or saved angle history.
final class LidAngleMonitor {
    private final class Sensor {
        let manager: IOHIDManager
        let device: IOHIDDevice
        let root: io_service_t
        init?() {
            let criteria: [String: Any] = ["PrimaryUsagePage": 0x20, "PrimaryUsage": 0x8a,
                                          "VendorID": 1452, "Product": "las", "Transport":"SPU"]
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
            IOHIDManagerSetDeviceMatching(manager, criteria as CFDictionary)
            guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, devices.count == 1,
                  let device = devices.first, IOHIDDeviceOpen(device, 0) == kIOReturnSuccess else { return nil }
            self.manager = manager
            self.device = device
            root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        }
        func angle() -> Int? {
            var buffer = [UInt8](repeating: 0, count: 16)
            var count = buffer.count
            guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &buffer, &count) == kIOReturnSuccess,
                  count >= 3, count <= buffer.count else { return nil }
            return LidApproach.angle(buffer)
        }
        func closed() -> Bool {
            guard root != 0, let value = IORegistryEntryCreateCFProperty(root,
                "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
            return (value as? NSNumber)?.boolValue == true
        }
        deinit {
            IOHIDDeviceClose(device, 0)
            if root != 0 { IOObjectRelease(root) }
        }
    }

    static func currentAngle() -> Int? { Sensor()?.angle() }

    private final class Run {
        private var sensor: Sensor?
        private var approach = LidApproach()
        private var failures = 0
        private var nextAngle: TimeInterval = 0
        private var delivered = false
        let signal: () -> Void
        let queue = DispatchQueue(label:"local.ari.LidStay.hinge", qos:.userInitiated)
        init(signal: @escaping () -> Void) { self.signal = signal }
        func start() {
            queue.async { [weak self] in
                guard let self else { return }
                self.sensor = Sensor()
                self.read()
            }
        }
        private func read() {
            guard let sensor else { return }
            let time = ProcessInfo.processInfo.systemUptime
            if time >= nextAngle {
                if let value = sensor.angle() {
                    approach.observe(value, at:time)
                    failures = 0
                } else {
                    failures += 1
                    if failures >= 3 { self.sensor = nil; return }
                }
                nextAngle = time + approach.nextAngleInterval(time)
            }
            var delay = max(0.002, nextAngle - time)
            if approach.nearClosing(time) {
                if !delivered, sensor.closed() {
                    delivered = true
                    DispatchQueue.main.async { [weak self] in self?.signal() }
                }
                if !delivered { delay = min(delay, 0.003) }
            } else { delivered = false }
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.read() }
        }
    }

    private var run: Run?
    func watch(_ enabled: Bool, signal: @escaping () -> Void) {
        if !enabled { run = nil; return }
        guard run == nil else { return }
        let next = Run(signal: signal)
        run = next
        next.start()
    }
    func stop() { run = nil }
}
