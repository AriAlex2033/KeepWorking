import CryptoKit
import Foundation

enum SessionScript {
    static func load(from url: URL, expectedSHA256: String) throws -> String {
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSHA256, let script = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "LidStay", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "应用的会话脚本未通过完整性校验，请重新安装干活不能停。"
            ])
        }
        return script
    }
}

enum PowerSessionResult {
    case finished, cancelled, error(String)
}

/// The controller shares one readback and shutdown path across Developer ID
/// and ad hoc builds. The test guardian cannot invoke either privileged route.
protocol PowerGuarding: AnyObject {
    var pending: Bool { get }
    var running: Bool { get }
    var ownsActiveSession: Bool { get }
    var original: Bool? { get }
    func start(recover: Bool, completion: @escaping (PowerSessionResult) -> Void) throws
    func heartbeat() throws
    func requestStop() throws
    var helperState: PowerHelperState { get }
    func start(recover: Bool, allowRegistration: Bool, completion: @escaping (PowerSessionResult) -> Void) throws
    func uninstallHelper(completion: @escaping (Bool) -> Void)
}

extension PowerGuarding {
    var helperState: PowerHelperState { .local }
    func start(recover: Bool, allowRegistration: Bool, completion: @escaping (PowerSessionResult) -> Void) throws {
        guard allowRegistration else { completion(.error("请先手动开启常驻并授权")); return }
        try start(recover: recover, completion: completion)
    }
    func uninstallHelper(completion: @escaping (Bool) -> Void) { completion(false) }
}

struct PowerRecord {
    var rootState = URL(fileURLWithPath: PowerBridge.path, isDirectory: true)
    var pending: Bool {
        var info = stat()
        return lstat(rootState.path, &info) == 0 || errno != ENOENT
    }
    var original: Bool? {
        switch readState("original") {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }

    func readState(_ file: String) -> String? {
        var metadata = stat()
        guard lstat(rootState.path, &metadata) == 0, metadata.st_uid == 0,
              metadata.st_mode == S_IFDIR | 0o755 else { return nil }
        let url = rootState.appendingPathComponent(file)
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              (info[.ownerAccountID] as? NSNumber)?.intValue == 0,
              (info[.posixPermissions] as? NSNumber)?.intValue == 0o644,
              let size = info[.size] as? NSNumber, size.intValue <= 256 else { return nil }
        return (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

}

#if !SHARED_CONTROL
/// Ad hoc builds retain the one-off authorized script. They never install
/// a daemon and the script text must match the digest compiled into this app.
final class SessionGuardian: PowerGuarding {
    private let record = PowerRecord()
    private var worker: Process?
    private var token = ""
    private var leaseDirectory: URL?
    var pending: Bool { record.pending }
    var original: Bool? { record.original }
    var running: Bool { worker != nil }
    var ownsActiveSession: Bool {
        running && !token.isEmpty && record.readState("token") == token && record.readState("status") == "on"
    }
    func heartbeat() throws { try writeLease(String(Int(Date().timeIntervalSince1970))) }
    func requestStop() throws { try writeLease("stop") }

    private func writeLease(_ value: String) throws {
        guard let directory = leaseDirectory else { return }
        try (value + "\n").write(to: directory.appendingPathComponent("lease"), atomically: true, encoding: .utf8)
    }

    func start(recover: Bool, completion: @escaping (PowerSessionResult) -> Void) throws {
        guard worker == nil else { throw NSError(domain: "LidStay", code: 4) }
        let mode = recover ? "recover" : "start"
        token = UUID().uuidString
        do {
            guard let scriptURL = Bundle.main.url(forResource: "session", withExtension: "sh") else {
                throw NSError(domain: "LidStay", code: 1, userInfo: [NSLocalizedDescriptionKey: "应用缺少会话守护文件，请重新构建或安装。"])
            }
            let script = try SessionScript.load(from: scriptURL, expectedSHA256: bundledSessionScriptSHA256)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("local.ari.LidStay.\(token)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            leaseDirectory = directory
            try writeLease(String(Int(Date().timeIntervalSince1970)))

            let ps = Process()
            let psPipe = Pipe()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps")
            ps.arguments = ["-p", String(getpid()), "-o", "lstart="]
            ps.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { _, new in new }
            ps.standardOutput = psPipe
            try ps.run()
            let parentStart = String(data: psPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            ps.waitUntilExit()
            guard ps.terminationStatus == 0 && !parentStart.isEmpty else {
                throw NSError(domain: "LidStay", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法确认应用进程身份，未修改睡眠设置。"])
            }

            let arguments = [mode, String(getpid()), parentStart, directory.appendingPathComponent("lease").path, token]
            let command = "umask 022; /usr/bin/lockf -k -t 0 '/Library/Application Support/local.ari.LidStay.operation-lock' /bin/sh -c " + CommandText.shellQuote(script) + " lidstay " + arguments.map(CommandText.shellQuote).joined(separator: " ")
            let source = "with timeout of 31536000 seconds\n do shell script " + CommandText.appleScriptString(command) + " with administrator privileges\nend timeout"
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            process.standardOutput = output
            process.standardError = output
            process.terminationHandler = { [weak self] result in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let message = String(data: data, encoding: .utf8) ?? ""
                DispatchQueue.main.async {
                    guard let self, self.worker === result else { return }
                    self.worker = nil
                    self.cleanupLease()
                    if result.terminationStatus == 0 { completion(.finished) }
                    else if message.contains("(-128)") || message.contains("User canceled") { completion(.cancelled) }
                    else if message.contains("already active") || message.contains("still running") ||
                                message.contains("already locked") || message.contains("Resource temporarily unavailable") {
                        completion(.error("已有会话正在运行"))
                    } else if message.contains("invalid ownership") || message.contains("Invalid original") {
                        completion(.error("恢复记录未通过安全检查"))
                    } else { completion(.error("未能完成睡眠设置操作")) }
                }
            }
            worker = process
            try process.run()
        } catch {
            worker = nil
            cleanupLease()
            throw error
        }
    }

    private func cleanupLease() {
        if let directory = leaseDirectory {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("lease"))
            try? FileManager.default.removeItem(at: directory)
        }
        leaseDirectory = nil
    }

    deinit { try? requestStop() }
}
#endif
