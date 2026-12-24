import Foundation
import CoreGraphics
import IOKit
import IOKit.pwr_mgt
import Darwin
import notify

/// Observes display/lid changes only. Construction and stop() belong on main.
/// Policy, retries, and any display/power changes remain with the controller.
final class PanelEvents {
    // Apple PowerManagement/pmconfigd/PMDisplay.m posts this after updating the
    // clamshell state on Apple Silicon. The notification is just a refresh hint;
    // the controller still reads the current state from IOKit.
    private static let lidNotification = "com.apple.system.powermanagement.clamshellstate"
    // IOPM.h: iokit_family_msg(sub_iokit_powermanagement, 0x100).
    // Swift cannot import that composed C macro; expand the SDK's bit fields.
    private static let clamshellStateMessage: UInt32 = (0x38 << 26) | (13 << 14) | 0x100
    private static var nextKey: UInt = 1
    private static var handlers: [UInt: (Bool) -> Void] = [:]

    // C callbacks receive an opaque integer key, never an unretained object.
    // Late/in-flight callbacks after unregistering cannot dereference freed memory.
    private static let displayCallback: CGDisplayReconfigurationCallBack = { _, flags, context in
        guard !flags.contains(.beginConfigurationFlag), let context = context else { return }
        enqueue(UInt(bitPattern: context))
    }

    private static let interestCallback: IOServiceInterestCallback = { context, _, message, _ in
        guard message == clamshellStateMessage, let context = context else { return }
        // The notification port is explicitly attached to DispatchQueue.main.
        let key = UInt(bitPattern: context)
        if Thread.isMainThread { handlers[key]?(true) }
        else { DispatchQueue.main.async { handlers[key]?(true) } }
    }

    private let key: UInt
    private let onLid: () -> Void
    private let onChange: () -> Void
    private var stopped = false
    private var displayRegistered = false
    private var notifyToken: Int32 = NOTIFY_TOKEN_INVALID
    private var interest: io_object_t = 0
    private var notificationPort: IONotificationPortRef?
    private var coalesced: DispatchWorkItem?
    private var settled: DispatchWorkItem?
    private var settleGeneration: UInt64 = 0

    init(onLid: @escaping () -> Void = {}, onChange: @escaping () -> Void) {
        precondition(Thread.isMainThread, "PanelEvents must be created on the main thread")
        precondition(Self.nextKey < UInt.max, "PanelEvents identity space exhausted")
        key = Self.nextKey
        Self.nextKey += 1
        self.onChange = onChange
        self.onLid = onLid
        Self.handlers[key] = { [weak self] in self?.receive(lid: $0) }

        let displayStatus = CGDisplayRegisterReconfigurationCallback(Self.displayCallback, context)
        displayRegistered = displayStatus == .success
        if !displayRegistered {
            NSLog("LidStay: display notification registration failed (%d)", displayStatus.rawValue)
        }

        let registrationKey = key
        let notifyStatus = notify_register_dispatch(Self.lidNotification, &notifyToken, .main) { _ in
            Self.handlers[registrationKey]?(true)
        }
        if notifyStatus != NOTIFY_STATUS_OK {
            notifyToken = NOTIFY_TOKEN_INVALID
            NSLog("LidStay: lid notification registration failed (%u); trying IOKit", notifyStatus)
        }
        // powerd posts its notification after asking WindowServer to blank.
        // Observe the kernel edge in parallel even when Darwin notify worked.
        registerInterest()
    }

    func stop() {
        precondition(Thread.isMainThread, "PanelEvents.stop() must run on the main thread")
        guard !stopped else { return }
        stopped = true
        coalesced?.cancel()
        settled?.cancel()
        coalesced = nil
        settled = nil
        Self.detach(key: key, displayRegistered: displayRegistered, notifyToken: notifyToken,
                    interest: interest, notificationPort: notificationPort)
        displayRegistered = false
        notifyToken = NOTIFY_TOKEN_INVALID
        interest = 0
        notificationPort = nil
    }

    private var context: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: key) }

    private static func enqueue(_ key: UInt) {
        // CG may call back synchronously inside a display configuration. Always
        // hop asynchronously to main so the controller cannot configure reentrantly.
        DispatchQueue.main.async { handlers[key]?(false) }
    }

    private func receive(lid: Bool) {
        guard !stopped else { return }
        if lid { onLid() }
        if coalesced == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, !self.stopped else { return }
                self.coalesced = nil
                self.onChange()
            }
            coalesced = work
            DispatchQueue.main.async(execute: work)
        }

        // Lid and display notifications can precede the final display topology.
        // One trailing refresh covers that short settling window without polling.
        settled?.cancel()
        settleGeneration &+= 1
        let generation = settleGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.stopped, self.settleGeneration == generation else { return }
            self.settled = nil
            self.onChange()
        }
        settled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    private func registerInterest() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            NSLog("LidStay: cannot create an IOKit lid notification port")
            return
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else {
            IONotificationPortDestroy(port)
            NSLog("LidStay: cannot find IOPMrootDomain for lid notifications")
            return
        }
        defer { IOObjectRelease(service) }
        IONotificationPortSetDispatchQueue(port, .main)
        let result = IOServiceAddInterestNotification(port, service, kIOGeneralInterest,
                                                      Self.interestCallback, context, &interest)
        guard result == KERN_SUCCESS else {
            if interest != 0 { IOObjectRelease(interest); interest = 0 }
            IONotificationPortDestroy(port)
            NSLog("LidStay: IOKit lid notification registration failed (%d)", result)
            return
        }
        notificationPort = port
    }

    private static func detach(key: UInt, displayRegistered: Bool, notifyToken: Int32,
                               interest: io_object_t, notificationPort: IONotificationPortRef?) {
        // Remove dispatch routing first. Even an unregister failure or a callback
        // already queued before cancellation is now harmless.
        handlers.removeValue(forKey: key)
        if displayRegistered {
            let result = CGDisplayRemoveReconfigurationCallback(displayCallback, UnsafeMutableRawPointer(bitPattern: key))
            if result != .success { NSLog("LidStay: removing display callback failed (%d)", result.rawValue) }
        }
        if notifyToken != NOTIFY_TOKEN_INVALID {
            let result = notify_cancel(notifyToken)
            if result != NOTIFY_STATUS_OK { NSLog("LidStay: removing lid callback failed (%u)", result) }
        }
        if interest != 0 {
            let result = IOObjectRelease(interest)
            if result != KERN_SUCCESS { NSLog("LidStay: removing IOKit callback failed (%d)", result) }
        }
        if let port = notificationPort {
            IONotificationPortSetDispatchQueue(port, nil)
            IONotificationPortDestroy(port)
        }
    }

    deinit {
        // Public lifecycle is main-thread-only, but tolerate a final reference
        // being released elsewhere without racing the routing dictionary.
        coalesced?.cancel()
        settled?.cancel()
        guard !stopped else { return }
        let key = key
        let displayRegistered = displayRegistered
        let notifyToken = notifyToken
        let interest = interest
        let port = notificationPort
        if Thread.isMainThread {
            Self.detach(key: key, displayRegistered: displayRegistered, notifyToken: notifyToken,
                        interest: interest, notificationPort: port)
        } else {
            DispatchQueue.main.async {
                Self.detach(key: key, displayRegistered: displayRegistered, notifyToken: notifyToken,
                            interest: interest, notificationPort: port)
            }
        }
    }
}
