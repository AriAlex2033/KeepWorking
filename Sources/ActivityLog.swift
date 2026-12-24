import Foundation
import Combine

/// Timestamped facts. nil denotes unavailable evidence. A panel's reported
/// activity is deliberately separate from screen sleep, lock and backlight.
struct ActivityEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    let date: Date
    let kind: String
    let title: String
    var detail = ""
    var issue = false
    var awake = false
    var display = false
    var lidClosed: Bool?
    var panelOnline: Bool?
    var panelActive: Bool?
    var external: Bool?
    var battery: Int?
    var onBattery = false
    var network = ""
    var cpu: Double?
    var gpu: Double?
    var rpm: [Int] = []
    var targets: [Int] = []
    var attempt: Int?
    var duration: TimeInterval?
    var screenAsleep: Bool?
    var locked = false
    var wifiRSSI: Int?
    var sleepDisabled: Bool?
    var gapStart: Date?
    var panelAwake: Bool?
    var powerSourceKnown: Bool?
    var displayRequested: Bool?
    var externalCount: Int?
    var thermal: Int?
    // A timestamped system observation associated with the precise lid edge.
    // Older history is decoded without this optional field.
    var auditedClosure: UUID?
}

final class ActivityLog: ObservableObject {
    static let sampleInterval: TimeInterval = 30
    static let gapInterval: TimeInterval = 75
    static let retentionDays = 90
    private static let recentLimit = 100
    @Published private(set) var recent: [ActivityEntry] = []
    @Published private(set) var writeFailed = false
    private(set) var previous: ActivityEntry?
    private let root: URL?
    private let writer = DispatchQueue(label: "local.ari.LidStay.activity", qos: .utility)
    private let clock: () -> Date
    private var lastPruneDay: Int?
    private var finished = false

    /// Only a temporary directory is passed from simulated tests. Diagnostics
    /// bypass directory lookup, creation, history loading and event writes.
    init(directory: URL? = nil, disabled: Bool = false, clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        root = disabled ? nil : (directory ?? FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first?.appendingPathComponent("local.ari.LidStay/Activity-v2", isDirectory: true))
        guard let root else { writeFailed = !disabled; return }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let today = clock()
            try prune(before: today)
            let files = try partitions()
            // Samples are kept separately to avoid decoding 90 days of history
            // just to show the last few events when the user launches the app.
            let oldest = cutoff(today)
            var sampled = false
            var visible: [ActivityEntry] = []
            for (url, day) in files where day >= Self.day(oldest) {
                if url.lastPathComponent.hasPrefix("samples-") {
                    if sampled { continue }
                    if let newest = try Self.read(url).filter({ $0.date >= oldest }).max(by: { $0.date < $1.date }) {
                        previous = newest
                        sampled = true
                    }
                } else if visible.count < Self.recentLimit {
                    let events = try Self.read(url).filter { $0.date >= oldest }
                    visible.append(contentsOf: events.reversed().prefix(Self.recentLimit - visible.count))
                }
                if sampled && visible.count >= Self.recentLimit { break }
            }
            recent = visible.sorted { $0.date > $1.date }
            if let event = recent.first, previous.map({ event.date >= $0.date }) ?? true { previous = event }
        } catch { writeFailed = true }
    }

    private static func day(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSince1970 / 86400))
    }

    private func cutoff(_ date: Date) -> Date {
        date.addingTimeInterval(-Double(Self.retentionDays) * 86400)
    }

    private func partitions() throws -> [(URL, Int)] {
        guard let root else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            .compactMap { url -> (URL, Int)? in
                guard url.pathExtension == "jsonl" else { return nil }
                let pieces = url.deletingPathExtension().lastPathComponent.split(separator: "-")
                guard pieces.count == 2, ["events", "samples"].contains(pieces[0]),
                      let day = Int(pieces[1]),
                      let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      attrs.isRegularFile == true, attrs.isSymbolicLink != true else { return nil }
                return (url, day)
            }.sorted { $0.1 > $1.1 }
    }

    private func prune(before now: Date) throws {
        let day = Self.day(now)
        guard lastPruneDay != day else { return }
        let oldest = Self.day(cutoff(now))
        for (url, day) in try partitions() where day < oldest {
            try FileManager.default.removeItem(at: url)
        }
        lastPruneDay = day
    }

    private static func read(_ url: URL) throws -> [ActivityEntry] {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        // A power cut during one append must not lose earlier valid samples.
        return data.split(separator: 10).compactMap { line in
            try? decoder.decode(ActivityEntry.self, from: line)
        }
    }

    private func persist(_ entry: ActivityEntry) throws {
        guard let root else { return }
        try prune(before: clock())
        let type = entry.kind == "sample" ? "samples" : "events"
        let url = root.appendingPathComponent("\(type)-\(Self.day(entry.date)).jsonl")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        var line = try encoder.encode(entry)
        line.append(10)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else { throw CocoaError(.fileWriteNoPermission) }
        if info.st_size > 0 {
            // Ensure a partial trailing line left by a crash cannot swallow
            // the next event. Empty lines are skipped when reading.
            line.insert(10, at: 0)
        }
        try file.write(contentsOf: line)
    }

    /// Main thread for production writes. A separate, ordered queue keeps disk
    /// work off the lid and display notification path.
    func append(_ entry: ActivityEntry) {
        guard root != nil, !finished else { return }
        if entry.kind != "sample" {
            let oldest = cutoff(clock())
            var visible = recent.filter { $0.date >= oldest }
            let index = visible.firstIndex { $0.date <= entry.date } ?? visible.endIndex
            visible.insert(entry,at:index)
            recent = Array(visible.prefix(Self.recentLimit))
        }
        writer.async { [self] in
            do { try persist(entry) }
            catch { DispatchQueue.main.async { [weak self] in self?.writeFailed = true } }
        }
    }

    /// Snapshot inclusive of both endpoints. Long date ranges can be read from
    /// a background queue without blocking heartbeats or event appends.
    func entries(from: Date, to: Date, eventsOnly: Bool = false) -> [ActivityEntry] {
        guard root != nil, to >= from else { return [] }
        let start = max(from, cutoff(clock()))
        guard start <= to else { return [] }
        writer.sync {}
        do {
            var rows = [ActivityEntry]()
            let days = Self.day(start)...Self.day(to)
            for (url, day) in try partitions() where days.contains(day) {
                if eventsOnly && url.lastPathComponent.hasPrefix("samples-") { continue }
                rows += try Self.read(url).filter { $0.date >= start && $0.date <= to }
            }
            return rows.sorted { $0.date > $1.date }
        } catch {
            DispatchQueue.main.async { [weak self] in self?.writeFailed = true }
            return []
        }
    }

    func finish() {
        finished = true
        writer.sync {}
    }
}
