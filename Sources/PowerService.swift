import Foundation
import Security
import ServiceManagement

enum PowerHelperState: Equatable {
    case local, unavailable, unregistered, needsApproval, enabled

    var key: String {
        #if SHARED_CONTROL
        switch self {
        case .local, .unavailable: return "请从“应用程序”打开完整的已签名版本"
        case .unregistered: return "首次使用永不休眠或风扇调速时，需授权一次"
        case .needsApproval:
            if #available(macOS 27.0, *) { return "已自动添加。请在“后台 App 活动”中打开“干活不能停”，无需点“＋”。" }
            return "请在系统设置的登录项中允许“干活不能停”在后台运行"
        case .enabled: return "已授权，永不休眠和风扇调速均可使用此授权"
        }
        #else
        switch self {
        case .local: return "本地版每次开启常驻时单独授权"
        case .unavailable: return "电源辅助程序不可用，请检查安装和签名"
        case .unregistered: return "首次开启常驻时申请后台授权"
        case .needsApproval: return "请在系统设置的登录项中允许电源辅助程序"
        case .enabled: return "电源辅助程序已获授权"
        }
        #endif
    }
    var installed: Bool { self == .enabled || self == .needsApproval }
}

/// The local script route is selected only for an explicitly ad hoc signed
/// build, never as a fallback when a managed approval is denied or revoked.
struct PowerRegistration {
    let status: () -> PowerHelperState
    let register: () throws -> Void
    let unregister: () throws -> Void

    static func configured() -> PowerGuarding {
        #if SHARED_CONTROL
        return SharedControl.shared.guardian()
        #else
        let identity = PowerBridge.identity(PowerBridge.client)
        if identity == .local { return SessionGuardian() }
        guard case .verified(let team) = identity,
              let requirement = PowerBridge.requirement(PowerBridge.daemon, team: team),
              verifiedHelper(requirement) else {
            return ManagedPowerGuardian(registration: .init(status: { .unavailable }, register: {}, unregister: {}),
                                        connect: { _ in nil })
        }
        let service = SMAppService.daemon(plistName: PowerBridge.plist)
        let registration = PowerRegistration(status: {
            switch service.status {
            case .enabled: return .enabled
            case .requiresApproval: return .needsApproval
            case .notRegistered: return .unregistered
            default: return .unavailable
            }
        }, register: { try service.register() }, unregister: { try service.unregister() })
        return ManagedPowerGuardian(registration: registration) { lost in
            PowerLink(requirement: requirement, lost: lost)
        }
        #endif
    }

    static func verifiedHelper(_ requirement: String) -> Bool {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/" + PowerBridge.program)
        var binary: SecStaticCode?, parsed: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &binary) == errSecSuccess, let binary,
              SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed
        else { return false }
        return SecStaticCodeCheckValidity(binary, .noNetworkAccess, parsed) == errSecSuccess
    }
}

protocol PowerTransport: AnyObject {
    var remote: PowerChannel? { get }
    func invalidate()
}

final class PowerLink: PowerTransport {
    private let connection: NSXPCConnection
    let remote: PowerChannel?
    init(requirement: String, lost: @escaping () -> Void) {
        let link = NSXPCConnection(machServiceName: PowerBridge.daemon, options: .privileged)
        connection = link
        link.setCodeSigningRequirement(requirement)
        link.remoteObjectInterface = NSXPCInterface(with: PowerChannel.self)
        link.interruptionHandler = lost
        link.invalidationHandler = lost
        link.resume()
        remote = link.remoteObjectProxyWithErrorHandler { _ in lost() } as? PowerChannel
    }
    func invalidate() { connection.invalidate() }
    deinit { invalidate() }
}

/// All mutable state and completion delivery are serialized on the main queue.
/// A generation prevents late interruption, timeout or heartbeat callbacks
/// from ending the next session.
final class ManagedPowerGuardian: PowerGuarding {
    private let registration: PowerRegistration
    private let connect: (@escaping () -> Void) -> PowerTransport?
    private let record: PowerRecord
    private var link: PowerTransport?
    private var generation = 0
    private var deadline: DispatchWorkItem?
    private var completion: ((PowerSessionResult) -> Void)?
    private var removing: ((Bool) -> Void)?
    private var outstanding = false
    private var stopping = false
    private var acknowledged: Bool?
    private(set) var ownsActiveSession = false
    var original: Bool? { acknowledged ?? record.original }
    var running: Bool { completion != nil }
    var pending: Bool { record.pending }
    var helperState: PowerHelperState { registration.status() }

    init(registration: PowerRegistration, record: PowerRecord = .init(),
         connect: @escaping (@escaping () -> Void) -> PowerTransport?) {
        self.registration = registration
        self.record = record
        self.connect = connect
    }

    func start(recover: Bool, completion: @escaping (PowerSessionResult) -> Void) throws {
        try start(recover: recover, allowRegistration: true, completion: completion)
    }

    func start(recover: Bool, allowRegistration: Bool, completion: @escaping (PowerSessionResult) -> Void) throws {
        guard !running, removing == nil else { throw PowerReply.busy }
        #if SHARED_CONTROL
        let mayRequest = helperState == .unregistered || helperState == .needsApproval
        #else
        let mayRequest = helperState == .unregistered
        #endif
        if allowRegistration && mayRequest {
            do { try registration.register() }
            catch {
                #if SHARED_CONTROL
                completion(.error(helperState == .needsApproval ? helperState.key : "操作未完成"))
                #else
                completion(.error(helperState == .needsApproval ? helperState.key : PowerHelperState.unavailable.key))
                #endif
                return
            }
        }
        guard helperState == .enabled else {
            completion(.error(helperState == .unregistered ? "请先手动开启常驻并授权" : helperState.key))
            return
        }
        self.completion = completion
        guard let remote = open() else { failed(); return }
        let id = generation
        if recover {
            stopping = true
            remote.recover { [weak self] code in self?.deliver(id) { $0.finish(code) } }
        } else {
            remote.begin { [weak self] code, original in
                self?.deliver(id) { guardian in
                    guard code == PowerReply.ok.rawValue else { guardian.finish(code); return }
                    guardian.acknowledged = original
                    guard !guardian.stopping else { return }
                    guardian.deadline?.cancel()
                    guardian.ownsActiveSession = true
                }
            }
        }
    }

    func heartbeat() throws {
        guard ownsActiveSession, !stopping, !outstanding, let remote = link?.remote else { return }
        #if SHARED_CONTROL
        guard helperState == .enabled else { try requestStop(); return }
        #endif
        let id = generation
        outstanding = true
        timeout()
        remote.renew { [weak self] ok in
            self?.deliver(id) { guardian in
                guard !guardian.stopping else { return }
                guardian.outstanding = false
                guardian.deadline?.cancel()
                if !ok { guardian.failed() }
            }
        }
    }

    func requestStop() throws {
        guard !stopping, running, let remote = link?.remote else { return }
        stopping = true
        let id = generation
        timeout()
        remote.end { [weak self] code in self?.deliver(id) { $0.finish(code) } }
    }

    func uninstallHelper(completion: @escaping (Bool) -> Void) {
        guard !running, removing == nil, !pending, helperState.installed else { completion(false); return }
        removing = completion
        // An unapproved daemon cannot be started for a removal handshake.
        if helperState == .needsApproval { unregister(); return }
        guard let remote = open() else { failed(); return }
        let id = generation
        remote.prepareRemoval { [weak self] ready in
            self?.deliver(id) { guardian in
                if ready { guardian.unregister() } else { guardian.failed() }
            }
        }
    }

    private func unregister() {
        guard !pending else { failed(); return }
        do {
            try registration.unregister()
            let removed = helperState == .unregistered
            reset()
            let reply = removing
            removing = nil
            reply?(removed)
        } catch { failed() }
    }

    private func open() -> PowerChannel? {
        generation += 1
        let id = generation
        link = connect { [weak self] in self?.deliver(id) { $0.failed() } }
        timeout()
        return link?.remote
    }

    private func deliver(_ id: Int, _ action: @escaping (ManagedPowerGuardian) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == id else { return }
            action(self)
        }
    }

    private func timeout() {
        deadline?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.failed() }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: item)
    }

    private func reset() {
        generation += 1
        deadline?.cancel()
        deadline = nil
        link?.invalidate()
        link = nil
        stopping = false
        outstanding = false
        acknowledged = nil
        ownsActiveSession = false
    }

    private func failed() {
        if let removal = removing {
            reset()
            removing = nil
            removal(false)
        } else { finish(PowerReply.failed.rawValue) }
    }

    private func finish(_ code: Int) {
        reset()
        let callback = completion
        completion = nil
        let reply = PowerReply(rawValue: code) ?? .failed
        callback?(reply == .ok ? .finished : .error(reply.key))
    }

    deinit { deadline?.cancel(); link?.invalidate() }
}
