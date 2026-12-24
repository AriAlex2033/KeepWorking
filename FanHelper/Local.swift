#if LOCAL_COOLING
import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt

/// Lifetime is one explicit authorization. No service registration, passwords,
/// user-controlled output paths, or permanent privileged installation.
final class LocalCoolingWorker {
    private let queue = DispatchQueue(label:"local.ari.LidStay.coolingLease", qos:.userInitiated)
    private let trial: CoolingTrial
    private let fd: Int32
    private var closed = false
    private var heartbeat = ProcessInfo.processInfo.systemUptime
    private var power:io_connect_t = 0
    private var port:IONotificationPortRef?
    private var notifier:io_object_t = 0
    private var events: [DispatchSourceSignal] = []
    private var timer: DispatchSourceTimer?

    static func connect(_ args:[String]) -> Int32? {
        guard args.count == 6, args[1]=="--session",
              let uuid = UUID(uuidString:args[2]), let uid=uid_t(args[3]), uid>0,
              let pid=pid_t(args[4]), pid>1, args[5].count==40 else { return nil }
        let fd = CoolingWire.socketFD()
        guard fd >= 0 else { return nil }
        guard CoolingWire.prepare(fd), CoolingWire.attach(fd,id:uuid,server:false),
              CoolingWire.peer(fd,uid:uid,pid:pid), CoolingWire.hostHash(pid:pid)==args[5] else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }
    init(fd:Int32, board:CoolingDevice, journal:CoolingJournal) {
        self.fd = fd
        trial = CoolingTrial(board,journal:journal)
    }

    private func stop() {
        guard !closed else { return }
        closed = true
        trial.regulator.release()
        Darwin.shutdown(fd,SHUT_RDWR)
    }

    private func observe() -> Bool {
        power = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { ref,_,kind,arg in
            guard let ref else { return }
            let worker = Unmanaged<LocalCoolingWorker>.fromOpaque(ref).takeUnretainedValue()
            switch kind {
            case 0xe0000280: // kIOMessageSystemWillSleep
                worker.stop()
                fallthrough
            case 0xe0000270: // kIOMessageCanSystemSleep
                IOAllowPowerChange(worker.power,Int(bitPattern:arg))
            default: break
            }
        },&notifier)
        guard power != 0, let port else { return false }
        IONotificationPortSetDispatchQueue(port, queue)

        for sig in [SIGTERM,SIGINT,SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal:sig,queue:queue)
            source.setEventHandler { [weak self] in self?.stop() }
            source.resume()
            events.append(source)
        }
        let clock = DispatchSource.makeTimerSource(queue:queue)
        clock.schedule(deadline:.now()+0.5,repeating:0.5)
        clock.setEventHandler { [weak self] in
            guard let self, !self.closed else { return }
            if ProcessInfo.processInfo.systemUptime-self.heartbeat >= 5 ||
               ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                self.stop()
            }
        }
        timer = clock
        clock.resume()
        return true
    }

    func run() -> Bool {
        defer {
            queue.sync {
                stop()
                timer?.cancel()
                events.forEach { $0.cancel() }
                if notifier != 0 { IODeregisterForSystemPower(&notifier) }
                if power != 0 { IOServiceClose(power) }
                if let port { IONotificationPortDestroy(port) }
            }
            Darwin.close(fd)
        }
        guard observe() else { return false }
        // A previous interrupted session can only be recovered by an explicit
        // request. Never apply a new target in the same recovery transaction.
        if trial.regulator.pending {
            guard let request = CoolingWire.receive(CoolingCommand.self,from:fd) else { return false }
            let answer:CoolingReply = queue.sync {
                guard !closed, case .release = request else { return .restoreFailed }
                return trial.cancel()
            }
            return CoolingWire.send(answer,to:fd) && answer == .automatic
        }
        while let command = CoolingWire.receive(CoolingCommand.self,from:fd) {
            let answer:CoolingReply = queue.sync {
                guard !closed else { return .disconnected }
                heartbeat = ProcessInfo.processInfo.systemUptime
                return trial.step(command,at:Date())
            }
            guard CoolingWire.send(answer,to:fd) else { break }
            if answer == .automatic || answer == .testPassed || answer.failed { break }
        }
        return queue.sync { trial.regulator.release() }
    }
}
#endif
