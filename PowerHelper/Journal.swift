import Foundation
import Darwin

/// Same root-owned journal and BSD operation lock as session.sh, including
/// recovery after upgrading or switching between local and signed builds.
final class PowerJournal {
    private let path: String
    private let uid: uid_t
    private var fd: Int32 = -1
    private let fields = ["worker_pid", "worker_start", "token", "status", "original"]

    init(path: String = PowerBridge.path, uid: uid_t = 0) {
        self.path = path
        self.uid = uid
    }

    var pending: Bool {
        var file = stat()
        return lstat(path, &file) == 0 || errno != ENOENT
    }

    func lock() throws {
        guard fd == -1 else { throw PowerReply.busy }
        let file = open(path + ".operation-lock", O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o644)
        guard file >= 0 else { throw PowerReply.invalidRecord }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_uid == uid, info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o022 == 0 else {
            close(file)
            throw PowerReply.invalidRecord
        }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else { close(file); throw PowerReply.busy }
        fd = file
    }

    func unlock() {
        guard fd >= 0 else { return }
        close(fd)
        fd = -1
    }

    private func validate() throws -> [String] {
        var info = stat()
        guard fd >= 0, lstat(path, &info) == 0, info.st_uid == uid, info.st_mode == S_IFDIR | 0o755,
              let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { throw PowerReply.invalidRecord }
        for name in names {
            guard fields.contains(where: { name == $0 || name == $0 + ".new" }),
                  lstat(path + "/" + name, &info) == 0, info.st_uid == uid, info.st_nlink == 1,
                  info.st_mode == S_IFREG | 0o644, info.st_size <= 256 else { throw PowerReply.invalidRecord }
        }
        return names
    }

    private func read(_ field: String) throws -> String {
        guard let value = try? String(contentsOfFile: path + "/" + field, encoding: .utf8) else {
            throw PowerReply.invalidRecord
        }
        return value.hasSuffix("\n") ? String(value.dropLast()) : value
    }

    func original(isWorkerAlive: (Int32, String) -> Bool) throws -> Bool? {
        let names = try validate()
        if names.contains("worker_pid"), names.contains("worker_start"),
           let pid = Int32(try read("worker_pid")), pid > 1,
           isWorkerAlive(pid, try read("worker_start")) { throw PowerReply.busy }
        // Both implementations commit the original value before any mutation.
        guard names.contains("original") else {
            guard !names.contains("status") else { throw PowerReply.invalidRecord }
            return nil
        }
        switch try read("original") {
        case "0": return false
        case "1": return true
        default: throw PowerReply.invalidRecord
        }
    }

    private func writeField(_ name: String, _ value: String) throws {
        let target = path + "/" + name
        let temp = target + ".new"
        if unlink(temp) != 0 && errno != ENOENT { throw PowerReply.failed }
        let file = open(temp, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard file >= 0 else { throw PowerReply.failed }
        defer { close(file) }
        let bytes = Array((value + "\n").utf8)
        guard fchmod(file, 0o644) == 0,
              bytes.withUnsafeBytes({ Darwin.write(file, $0.baseAddress, $0.count) }) == bytes.count,
              fsync(file) == 0, rename(temp, target) == 0 else { throw PowerReply.failed }
    }

    func begin(_ original: Bool, token: UUID) throws {
        guard fd >= 0, mkdir(path, 0o755) == 0 else { throw PowerReply.busy }
        do {
            guard chmod(path, 0o755) == 0, try validate().isEmpty else { throw PowerReply.invalidRecord }
            try writeField("original", original ? "1" : "0")
            try writeField("token", token.uuidString)
            try writeField("status", "starting")
            guard try self.original(isWorkerAlive: { _,_ in true }) == original else { throw PowerReply.invalidRecord }
        } catch {
            try? clear()
            throw error
        }
    }

    func status(_ value: String) throws {
        _ = try validate()
        try writeField("status", value)
    }

    func clear() throws {
        let names = try validate()
        // Delete the original last. A crash during cleanup remains recoverable.
        for field in fields {
            for name in [field + ".new", field] where names.contains(name) {
                guard unlink(path + "/" + name) == 0 else { throw PowerReply.failed }
            }
        }
        guard rmdir(path) == 0 else { throw PowerReply.failed }
    }

    deinit { unlock() }
}
