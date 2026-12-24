import Foundation
import IOKit
import IOKit.pwr_mgt

private final class Service: NSObject, NSXPCListenerDelegate {
    let queue = DispatchQueue(label: "local.ari.LidStay.Cooling.service")
    let control = CoolingRegulator(Board(), Journal())
    var owner: UUID?
    var sleeping = false
    var power: io_connect_t = 0
    var port: IONotificationPortRef?
    var notifier: io_object_t = 0
    private var timer: DispatchSourceTimer?
    private var termination: DispatchSourceSignal?

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let peer = Peer(self)
        connection.exportedInterface = NSXPCInterface(with: CoolingChannel.self)
        connection.exportedObject = peer
        connection.interruptionHandler = { peer.close() }
        connection.invalidationHandler = { peer.close() }
        connection.resume()
        return true
    }

    func start() {
        _ = control.release()
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now() + 1, repeating: 1)
        clock.setEventHandler { [self] in
            control.watchdog(now: Date(), pressure: ProcessInfo.processInfo.thermalState)
            if !control.active { owner = nil }
        }
        timer = clock
        clock.resume()
        signal(SIGTERM, SIG_IGN)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        stop.setEventHandler { [self] in _ = control.release(); exit(EXIT_SUCCESS) }
        termination = stop
        stop.resume()

        // Release before acknowledging system sleep, independently of the GUI.
        power = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { ref, _, kind, arg in
            guard let ref else { return }
            let service = Unmanaged<Service>.fromOpaque(ref).takeUnretainedValue()
            switch kind {
            case 0xe0000280: // kIOMessageSystemWillSleep
                service.sleeping = true
                service.owner = nil
                service.control.release()
                fallthrough
            case 0xe0000270: // kIOMessageCanSystemSleep
                IOAllowPowerChange(service.power, Int(bitPattern: arg))
            case 0xe0000300: // kIOMessageSystemHasPoweredOn
                service.sleeping = false
            default: break
            }
        }, &notifier)
        if let port { IONotificationPortSetDispatchQueue(port, queue) }
    }
}

private final class Peer: NSObject, CoolingChannel {
    private let id = UUID()
    private let server: Service
    private var closed = false
    private var started = false

    init(_ server: Service) { self.server = server }
    func refresh(_ profile: Data, reply: @escaping (Bool) -> Void) {
        server.queue.async { [self] in
            guard !closed, !server.sleeping, server.power != 0, server.port != nil,
                  server.owner == id || (server.owner == nil && !started),
                  profile.count < 64000,
                  let decoded = try? JSONDecoder().decode(CoolingProfile.self, from: profile) else {
                reply(false); return
            }
            started = true
            let ok = server.control.refresh(decoded, now: Date())
            server.owner = ok ? id : nil
            if !ok { closed = true }
            reply(ok)
        }
    }

    func releaseFans(reply: @escaping (Bool) -> Void) { close(reply) }

    func close(_ reply: ((Bool) -> Void)? = nil) {
        server.queue.async { [self] in
            closed = true
            guard server.owner == id else { reply?(!server.control.pending); return }
            server.owner = nil
            let ok = server.control.release()
            reply?(ok)
        }
    }
}

#if LOCAL_COOLING
// Only the macOS-approved, hash-pinned local helper has this entry point.
// The signed launch daemon below retains its original peer requirements.
if CommandLine.arguments.count > 1 {
    guard geteuid()==0, getuid()==0 else { exit(EXIT_FAILURE) }
    let board = Board(local:true), journal = Journal(local:true)
    if CommandLine.arguments == [CommandLine.arguments[0],"--recover"] {
        let restore = CoolingRegulator(board,journal,guardedSession:true)
        for _ in 0..<8 {
            if restore.release() { exit(EXIT_SUCCESS) }
            Thread.sleep(forTimeInterval:0.25)
        }
        exit(EXIT_FAILURE)
    }
    guard let channel = LocalCoolingWorker.connect(CommandLine.arguments) else { exit(EXIT_FAILURE) }
    let worker = LocalCoolingWorker(fd:channel,board:board,journal:journal)
    exit(worker.run() ? EXIT_SUCCESS:EXIT_FAILURE)
}
#endif
guard geteuid() == 0,
      let requirement = CoolingBridge.requirement(for: CoolingBridge.client) else { exit(EXIT_FAILURE) }
private let service = Service()
service.start()
private let listener = NSXPCListener(machServiceName: CoolingBridge.daemon)
listener.delegate = service
listener.setConnectionCodeSigningRequirement(requirement)
listener.resume()
dispatchMain()
