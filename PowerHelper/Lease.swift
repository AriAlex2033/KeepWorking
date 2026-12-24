import Foundation

/// Runs exclusively on the helper's serial queue. All hardware access is
/// supplied by main.swift, so tests link no power writer or daemon entry point.
final class PowerLease {
    let journal: PowerJournal
    private let read: () -> Bool?
    private let write: (Bool) -> Void
    private let wait: () -> Void
    private let alive: (Int32, String) -> Bool
    private var owner: UUID?
    private var removal: UUID?
    private var deadline: TimeInterval = 0

    init(journal: PowerJournal, read: @escaping () -> Bool?, write: @escaping (Bool) -> Void,
         alive: @escaping (Int32, String) -> Bool, wait: @escaping () -> Void = { Thread.sleep(forTimeInterval: 0.1) }) {
        self.journal = journal
        self.read = read
        self.write = write
        self.alive = alive
        self.wait = wait
    }

    private func setVerified(_ value: Bool) -> Bool {
        write(value)
        for _ in 0..<20 {
            if read() == value { return true }
            wait()
        }
        return false
    }

    func begin(_ id: UUID, now: TimeInterval, protected: Bool) throws -> Bool {
        guard owner == nil, removal == nil else { throw PowerReply.busy }
        guard !protected else { throw PowerReply.failed }
        try journal.lock()
        do {
            guard !journal.pending else { throw PowerReply.busy }
            guard let original = read() else { throw PowerReply.failed }
            try journal.begin(original, token: id)
            do {
                guard setVerified(true) else { throw PowerReply.failed }
                try journal.status("on")
            } catch {
                try restore()
                throw error
            }
            owner = id
            deadline = now + 15
            return original
        } catch {
            journal.unlock()
            throw error
        }
    }

    func renew(_ id: UUID, now: TimeInterval, protected: Bool) -> Bool {
        guard owner == id else { return false }
        watchdog(now: now, protected: protected)
        guard owner == id else { return false }
        deadline = now + 15
        return true
    }

    func watchdog(now: TimeInterval, protected: Bool) {
        guard let owner, protected || now >= deadline else { return }
        try? close(owner)
    }

    private func restore() throws {
        guard let original = try journal.original(isWorkerAlive: alive) else {
            try journal.clear()
            return
        }
        // Even if out of disk space, try to restore a validated original value.
        try? journal.status("restoring")
        guard setVerified(original) else {
            try? journal.status("error")
            throw PowerReply.unverified
        }
        try journal.clear()
    }

    func close(_ id: UUID) throws {
        if removal == id { removal = nil; journal.unlock(); return }
        guard owner == id else { throw PowerReply.busy }
        defer { owner = nil; journal.unlock() }
        try restore()
    }

    func recover() throws {
        guard owner == nil, removal == nil else { throw PowerReply.busy }
        try journal.lock()
        defer { journal.unlock() }
        if journal.pending { try restore() }
    }

    /// Hold the operation lock until the daemon exits or the uninstalling
    /// connection disappears. A concurrent start may not race unregistration.
    func prepareRemoval(_ id: UUID) throws {
        guard owner == nil, removal == nil else { throw PowerReply.busy }
        try journal.lock()
        guard !journal.pending else { journal.unlock(); throw PowerReply.busy }
        removal = id
    }

    func shutdown() {
        if let owner { try? close(owner) }
    }
}
