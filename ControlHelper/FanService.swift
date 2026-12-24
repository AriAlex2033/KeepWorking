import Foundation
import IOKit
import IOKit.pwr_mgt

/// One actuator lease per signed client connection. Registering or probing
/// the service never starts a fan session. Power has its own independent lease.
final class FanService {
    private let queue = DispatchQueue(label:PowerBridge.daemon+".fans",qos:.userInitiated)
    private let journal = Journal(local:true)
    private var owner:UUID?
    private var removal:UUID?
    private var trial:CoolingTrial?
    private var lastBeat:TimeInterval = 0
    private var lockFD:Int32 = -1
    private var timer:DispatchSourceTimer?
    private var power:io_connect_t = 0
    private var port:IONotificationPortRef?
    private var notifier:io_object_t = 0
    private var sleeping = false
    private var stopping = false
    private var now:TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var highPressure:Bool {
        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    // Also excludes a pre-upgrade one-shot helper that is completing a lease.
    private func lock() -> Bool {
        guard lockFD == -1 else { return false }
        #if CONTROL_TEST_BOARD
        let path = TestBoard.lockPath
        let ownerUID = getuid()
        #else
        let path = "/private/var/run/local.ari.LidStay.Cooling.local.lock"
        let ownerUID:uid_t = 0
        #endif
        let fd = open(path,
                      O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK,0o644)
        guard fd >= 0 else { return false }
        var info = stat()
        guard fstat(fd,&info)==0, info.st_uid==ownerUID, info.st_nlink==1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o022 == 0,
              flock(fd,LOCK_EX | LOCK_NB)==0 else { Darwin.close(fd); return false }
        lockFD = fd
        return true
    }

    private func unlock() {
        if lockFD >= 0 { Darwin.close(lockFD); lockFD = -1 }
    }

    @discardableResult private func recover() -> Bool {
        guard owner == nil, removal == nil else { return false }
        guard journal.pending else { return true }
        guard lock() else { return false }
        defer { unlock() }
        return CoolingRegulator(Board(local:true),journal,guardedSession:true).release()
    }

    private func release() {
        guard owner != nil else { return }
        _ = trial?.regulator.release()
        trial = nil
        owner = nil
        unlock()
    }

    func start() {
        #if !CONTROL_TEST_BOARD
        power = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { ref,_,kind,arg in
            guard let ref else { return }
            let handler = Unmanaged<FanService>.fromOpaque(ref).takeUnretainedValue()
            switch kind {
            case 0xe0000280:
                handler.sleeping = true
                handler.release()
                fallthrough
            case 0xe0000270: IOAllowPowerChange(handler.power,Int(bitPattern:arg))
            case 0xe0000300: handler.sleeping = false
            default: break
            }
        },&notifier)
        if let port { IONotificationPortSetDispatchQueue(port,queue) }
        #endif
        queue.async { [self] in
            recover()
            let clock = DispatchSource.makeTimerSource(queue:queue)
            clock.schedule(deadline:.now()+1,repeating:1,leeway:.milliseconds(80))
            clock.setEventHandler { [weak self] in
                guard let self, !self.stopping else { return }
                if self.owner != nil {
                    if !(0..<5).contains(self.now-self.lastBeat) || self.highPressure { self.release() }
                } else if self.journal.pending && self.removal == nil && !self.sleeping {
                    self.recover()
                }
            }
            self.timer = clock
            clock.resume()
        }
    }

    func submit(_ id:UUID, request:Data, reply:@escaping (CoolingReply)->Void) {
        queue.async { [self] in
            guard !stopping, removal == nil, owner == nil || owner == id else { reply(.occupied); return }
            guard (1...CoolingWire.maxMessage).contains(request.count),
                  let cmd=try? JSONDecoder().decode(CoolingCommand.self,from:request) else {
                if owner == id { release() }
                reply(.rejected)
                return
            }
            if case .release = cmd, owner == nil {
                reply(recover() ? .automatic:.restoreFailed)
                return
            }
            #if CONTROL_TEST_BOARD
            let attached = TestBoard.attached
            #else
            let attached = power != 0 && port != nil
            #endif
            guard attached, !sleeping, !highPressure else {
                release()
                reply(.sensors)
                return
            }
            if owner == nil {
                guard !journal.pending else { reply(.restoreFailed); return }
                guard lock() else { reply(.occupied); return }
                owner = id
                trial = CoolingTrial(Board(local:true),journal:journal)
            }
            lastBeat = now
            let result = trial?.step(cmd,at:Date()) ?? .disconnected
            if result.failed || result == .automatic || result == .testPassed { release() }
            reply(result)
        }
    }

    func detach(_ id:UUID) {
        queue.async { [self] in
            if owner == id { release() }
            if removal == id { removal=nil; unlock() }
        }
    }

    func reserveRemoval(_ id:UUID) -> Bool {
        queue.sync {
            guard owner==nil, removal==nil, !journal.pending, lock() else { return false }
            removal=id
            return true
        }
    }

    func shutdown() {
        queue.sync {
            stopping=true
            timer?.cancel()
            release()
            if removal != nil { unlock() }
            if notifier != 0 { IODeregisterForSystemPower(&notifier) }
            if power != 0 { IOServiceClose(power) }
            if let port { IONotificationPortDestroy(port) }
        }
    }
}
