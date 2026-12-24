import Foundation
import Darwin

/// Only fixed system executables and typed parameters. Never use a shell, any
/// path from the caller, or the caller's environment in the privileged process.
private enum Operation {
    case power(Bool)
    case legacyWorker(Int32)

    func run() -> String? {
        let task = Process()
        let output = Pipe()
        switch self {
        case .power(let disabled):
            task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            task.arguments = ["disablesleep", disabled ? "1" : "0"]
        case .legacyWorker(let pid):
            task.executableURL = URL(fileURLWithPath: "/bin/ps")
            task.arguments = ["-p", String(pid), "-o", "lstart="]
        }
        task.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in done.signal() }
        do { try task.run() } catch { return nil }
        if done.wait(timeout: .now() + 3) == .timedOut {
            if task.isRunning { task.terminate() }
            // Keep the kernel lock until this child can no longer apply a
            // late write after a rollback or the start of another session.
            task.waitUntilExit()
            return nil
        }
        guard task.terminationStatus == 0 else { return nil }
        return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class Service: NSObject, NSXPCListenerDelegate {
    let queue = DispatchQueue(label: PowerBridge.daemon + ".operations")
    #if SHARED_CONTROL
    let fans = FanService()
    #endif
    let lease = PowerLease(journal: PowerJournal(), read: { PowerSnapshot.read().sleepDisabled },
                           write: { _ = Operation.power($0).run() },
                           alive: { pid, start in
                               guard kill(pid, 0) == 0 || errno != ESRCH else { return false }
                               guard let observed = Operation.legacyWorker(pid).run() else { return true }
                               return observed == start
                           })
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var protected: Bool { ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue }
    private var timer: DispatchSourceTimer?
    private var termination: DispatchSourceSignal?

    func start() {
        #if SHARED_CONTROL
        fans.start()
        #endif
        signal(SIGTERM, SIG_IGN)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        stop.setEventHandler { [self] in
            #if SHARED_CONTROL
            fans.shutdown()
            #endif
            lease.shutdown()
            exit(EXIT_SUCCESS)
        }
        termination = stop
        stop.resume()
        // A launchd restart after a crash only restores, never re-enables.
        queue.async { [self] in
            if lease.journal.pending { try? lease.recover() }
        }
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now() + 1, repeating: 1)
        clock.setEventHandler { [self] in lease.watchdog(now: now, protected: protected) }
        timer = clock
        clock.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        #if SHARED_CONTROL
        // A valid copy from another login session cannot start a privileged
        // action on behalf of the currently active desktop.
        var console = stat()
        guard connection.effectiveUserIdentifier > 0,
              stat("/dev/console",&console)==0,
              console.st_uid == connection.effectiveUserIdentifier else { return false }
        #endif
        let peer = Peer(self)
        connection.exportedInterface = NSXPCInterface(with: PowerChannel.self)
        connection.exportedObject = peer
        connection.interruptionHandler = { peer.close() }
        connection.invalidationHandler = { peer.close() }
        connection.resume()
        return true
    }
}

private final class Peer: NSObject, PowerChannel {
    private let id = UUID()
    private let service: Service
    private var used = false
    private var closed = false
    init(_ service: Service) { self.service = service }

    private func once(_ operation: () throws -> Void) -> Int {
        guard !used, !closed else { return PowerReply.busy.rawValue }
        used = true
        do { try operation(); return PowerReply.ok.rawValue }
        catch { return ((error as? PowerReply) ?? .failed).rawValue }
    }

    func begin(reply: @escaping (Int, Bool) -> Void) {
        service.queue.async { [self] in
            var original = false
            let status = once {
                original = try service.lease.begin(id, now: service.now, protected: service.protected)
            }
            reply(status, original)
        }
    }

    func renew(reply: @escaping (Bool) -> Void) {
        service.queue.async { [self] in
            reply(!closed && service.lease.renew(id, now: service.now, protected: service.protected))
        }
    }

    func recover(reply: @escaping (Int) -> Void) {
        service.queue.async { [self] in reply(once { try service.lease.recover() }) }
    }

    func prepareRemoval(reply: @escaping (Bool) -> Void) {
        service.queue.async { [self] in
            reply(once {
                try service.lease.prepareRemoval(id)
                #if SHARED_CONTROL
                guard service.fans.reserveRemoval(id) else {
                    try? service.lease.close(id)
                    throw PowerReply.busy
                }
                #endif
            } == PowerReply.ok.rawValue)
        }
    }

    #if SHARED_CONTROL
    func handshake(reply: @escaping (Int)->Void) {
        service.queue.async { [self] in reply(closed ? 0:PowerBridge.protocolVersion) }
    }

    func regulate(_ request:Data, reply:@escaping (Int)->Void) {
        service.queue.async { [self] in
            guard !closed, !used, !request.isEmpty, request.count <= CoolingWire.maxMessage else {
                reply(Int(CoolingReply.rejected.rawValue))
                return
            }
            service.fans.submit(id,request:request) { reply(Int($0.rawValue)) }
        }
    }
    #endif

    func end(reply: @escaping (Int) -> Void) { close(reply) }
    func close(_ reply: ((Int) -> Void)? = nil) {
        service.queue.async { [self] in
            guard !closed else { reply?(PowerReply.busy.rawValue); return }
            closed = true
            #if SHARED_CONTROL
            service.fans.detach(id)
            #endif
            do { try service.lease.close(id); reply?(PowerReply.ok.rawValue) }
            catch { reply?(((error as? PowerReply) ?? .failed).rawValue) }
        }
    }
}

guard geteuid() == 0, case let .verified(team) = PowerBridge.identity(PowerBridge.daemon),
      let requirement = PowerBridge.requirement(PowerBridge.client, team: team) else { exit(EXIT_FAILURE) }
private let service = Service()
private let listener = NSXPCListener(machServiceName: PowerBridge.daemon)
listener.setConnectionCodeSigningRequirement(requirement)
listener.delegate = service
service.start()
listener.resume()
dispatchMain()
