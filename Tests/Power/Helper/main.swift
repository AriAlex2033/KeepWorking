import Foundation
import Security

let bundledSessionScriptSHA256 = "disabled"
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("kw-power-tests-" + UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: root) }

func check(_ ok: Bool, line: UInt = #line) {
    if !ok { print("FAIL power helper at line \(line)"); exit(1) }
}

func rejects(_ code: PowerReply, _ call: () throws -> Void, line: UInt = #line) {
    do { try call(); check(false, line: line) }
    catch { check((error as? PowerReply) == code, line: line) }
}

func drain() {
    var finished = false
    DispatchQueue.main.async { finished = true }
    let end = Date().addingTimeInterval(1)
    while !finished && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
    check(finished)
}

final class Rig {
    let url = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var value: Bool? = false
    var blocked: Bool?
    var writes = [Bool]()
    var workerAlive = false
    lazy var journal = PowerJournal(path: url.path, uid: getuid())
    lazy var lease = PowerLease(journal: journal, read: { [unowned self] in self.value },
                               write: { [unowned self] desired in
                                   self.writes.append(desired)
                                   if desired != self.blocked { self.value = desired }
                               }, alive: { [unowned self] pid, start in
                                   self.workerAlive && pid == 1234 && start == "TEST 1234"
                               }, wait: {})

    func field(_ name: String, _ text: String) throws {
        let file = url.appendingPathComponent(name)
        try (text + "\n").write(to: file, atomically: false, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    }

    func legacy() throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        try field("original", "0")
        try field("worker_pid", "1234")
        try field("worker_start", "TEST 1234")
        try field("status", "on")
        value = true
    }
}

let client = UUID()
let other = UUID()
do {
    check(PowerBridge.identity(PowerBridge.client) == .local)
    check(PowerBridge.identity(PowerBridge.daemon) == .invalid)
    check(PowerRegistration.configured() is SessionGuardian)
    for id in [PowerBridge.client, PowerBridge.daemon] {
        let rule = PowerBridge.requirement(id, team: "123ABCDE45")!
        var parsed: SecRequirement?
        check(SecRequirementCreateWithString(rule as CFString, [], &parsed) == errSecSuccess && parsed != nil)
        var code: SecCode?
        check(SecCodeCopySelf([], &code) == errSecSuccess)
        check(SecCodeCheckValidity(code!, .noNetworkAccess, parsed) != errSecSuccess)
    }
    check(PowerBridge.requirement("other", team: "123ABCDE45") == nil)
    check(PowerBridge.requirement(PowerBridge.daemon, team: "ABC\" or 1=") == nil)
    check(PowerBridge.requirement(PowerBridge.client, team: "123ABCDE45\n") == nil)
    print("PASS: local build selects one-off authorization, signed peer rules parse and reject ad hoc code")
}

for original in [false, true] {
    let rig = Rig()
    rig.value = original
    let before = try rig.lease.begin(client, now: 0, protected: false)
    check(before == original && rig.journal.pending && rig.value == true)
    rejects(.busy) { _ = try rig.lease.begin(other, now: 1, protected: false) }
    rejects(.busy) { try rig.lease.close(other) }
    rejects(.busy) { try rig.lease.prepareRemoval(other) }
    rejects(.busy) { try rig.lease.recover() }
    check(!rig.lease.renew(other, now: 12, protected: false))
    check(rig.lease.renew(client, now: 14, protected: false))
    rig.lease.watchdog(now: 18, protected: false)
    check(rig.journal.pending)
    // Exercise the actual BSD lock used by the legacy shell, only on a temp file.
    let lock = Process()
    lock.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
    lock.arguments = ["-k", "-s", "-t", "0", rig.url.path + ".operation-lock", "/usr/bin/true"]
    try lock.run()
    lock.waitUntilExit()
    check(lock.terminationStatus == EX_TEMPFAIL)
    try rig.lease.close(client)
    check(!rig.journal.pending && rig.value == original && rig.writes == [true, original])
}
print("PASS: both original values, session ownership, repeated renewal, legacy lock exclusion")

do {
    let rig = Rig()
    rig.value = nil
    rejects(.failed) { _ = try rig.lease.begin(client, now: 0, protected: false) }
    check(rig.writes.isEmpty && !rig.journal.pending)
    rig.value = false
    rig.blocked = true
    rejects(.failed) { _ = try rig.lease.begin(client, now: 0, protected: false) }
    check(!rig.journal.pending && rig.writes == [true, false])
    rig.blocked = false
    _ = try rig.lease.begin(client, now: 0, protected: false)
    rejects(.unverified) { try rig.lease.close(client) }
    check(rig.journal.pending && rig.value == true)
    rejects(.busy) { try rig.lease.prepareRemoval(client) }
    rejects(.busy) { _ = try rig.lease.begin(other, now: 0, protected: false) }
    rig.blocked = nil
    try rig.lease.recover()
    check(!rig.journal.pending && rig.value == false)
    try rig.lease.prepareRemoval(other)
    rejects(.busy) { _ = try rig.lease.begin(client, now: 0, protected: false) }
    try rig.lease.close(other)
    _ = try rig.lease.begin(client, now: 0, protected: false)
    rig.lease.shutdown()
    check(rig.value == false && !rig.journal.pending)
    print("PASS: unreadable original, failed enable rollback, failed restore retained, uninstall lock, SIGTERM path")
}

do {
    let rig = Rig()
    rejects(.failed) { _ = try rig.lease.begin(client, now: 0, protected: true) }
    _ = try rig.lease.begin(client, now: 0, protected: false)
    check(!rig.lease.renew(client, now: 15, protected: false))
    check(!rig.journal.pending && rig.value == false)
    _ = try rig.lease.begin(client, now: 20, protected: false)
    rig.lease.watchdog(now: 21, protected: true)
    check(!rig.journal.pending && rig.value == false)
    _ = try rig.lease.begin(client, now: 22, protected: false)
    rig.lease.watchdog(now: 50, protected: false)
    check(!rig.journal.pending && rig.value == false)
    _ = try rig.lease.begin(client, now: 53, protected: false)
    rig.journal.unlock() // simulate a crash that dropped the kernel lock
    let fresh = PowerLease(journal: PowerJournal(path: rig.url.path, uid: getuid()),
                           read: { rig.value }, write: { rig.value = $0 }, alive: { _,_ in false }, wait: {})
    try fresh.recover()
    check(!rig.journal.pending && rig.value == false)
    print("PASS: stale heartbeat, thermal protection, lost client, simulated crash and fresh helper recovery")
}

do {
    let rig = Rig()
    try rig.legacy()
    rig.workerAlive = true
    rejects(.busy) { try rig.lease.recover() }
    rig.workerAlive = false
    try rig.field("original", "0 garbage")
    rejects(.invalidRecord) { try rig.lease.recover() }
    try rig.field("original", "0")
    try rig.field("injected", "0")
    rejects(.invalidRecord) { try rig.lease.recover() }
    try fm.removeItem(at: rig.url.appendingPathComponent("injected"))
    let link = rig.url.appendingPathComponent("token")
    try fm.createSymbolicLink(at: link, withDestinationURL: rig.url.appendingPathComponent("original"))
    rejects(.invalidRecord) { try rig.lease.recover() }
    try fm.removeItem(at: link)
    try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: rig.url.path)
    rejects(.invalidRecord) { try rig.lease.recover() }
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.url.path)
    check(rig.writes.isEmpty && rig.journal.pending)
    try rig.lease.recover()
    check(!rig.journal.pending && rig.writes == [false])
    print("PASS: legacy migration refuses live worker, malformed state, unknown files, symlinks and unsafe modes")
}

final class FakeLink: NSObject, PowerTransport, PowerChannel {
    var remote: PowerChannel? { self }
    var invalidated = false
    var ready = true
    let lost: () -> Void
    init(lost: @escaping () -> Void) { self.lost = lost }
    func invalidate() { invalidated = true }
    func begin(reply: @escaping (Int, Bool) -> Void) { reply(0, false) }
    func renew(reply: @escaping (Bool) -> Void) { reply(true) }
    func end(reply: @escaping (Int) -> Void) { reply(0) }
    func recover(reply: @escaping (Int) -> Void) { reply(0) }
    func prepareRemoval(reply: @escaping (Bool) -> Void) { reply(ready) }
}

do {
    let rig = Rig()
    var status = PowerHelperState.unregistered
    var registrations = 0
    var removals = 0
    var events = [String]()
    var links = [FakeLink]()
    let manager = PowerRegistration(status: { status }, register: {
        registrations += 1
        status = .needsApproval
    }, unregister: {
        removals += 1
        status = .unregistered
    })
    let guardian = ManagedPowerGuardian(registration: manager, record: .init(rootState: rig.url)) { lost in
        let link = FakeLink(lost: lost)
        links.append(link)
        return link
    }
    let finish: (PowerSessionResult) -> Void = {
        switch $0 {
        case .finished: events.append("OK")
        case .error(let key): events.append(key)
        case .cancelled: check(false)
        }
    }
    try guardian.start(recover: false, allowRegistration: false, completion: finish)
    check(!guardian.running && registrations == 0 && links.isEmpty)
    try guardian.start(recover: false, completion: finish)
    check(registrations == 1 && links.isEmpty && events.last == status.key)
    status = .enabled
    try guardian.start(recover: false, allowRegistration: false, completion: finish)
    drain()
    check(registrations == 1 && guardian.ownsActiveSession && guardian.original == false)
    try guardian.heartbeat()
    guardian.uninstallHelper { check(!$0) }
    try guardian.requestStop()
    drain()
    check(events.last == "OK" && links[0].invalidated && !guardian.running && removals == 0)
    try guardian.start(recover: false, completion: finish)
    links[0].lost()
    drain()
    check(guardian.ownsActiveSession && registrations == 1)
    links[1].lost()
    drain()
    check(!guardian.running && events.last == PowerReply.failed.key)
    try guardian.start(recover: true, completion: finish)
    drain()
    check(!guardian.running && events.last == "OK")
    try rig.legacy()
    guardian.uninstallHelper { check(!$0) }
    check(removals == 0)
    try rig.lease.recover()
    var removed = false
    guardian.uninstallHelper { removed = $0 }
    drain()
    check(removed && removals == 1 && status == .unregistered && links.last?.invalidated == true)
    status = .needsApproval
    guardian.uninstallHelper { check($0) }
    check(removals == 2 && status == .unregistered && registrations == 1)
    print("PASS: mock approval and reuse, no startup prompt, stale callbacks ignored, loss, recovery and verified removal")
}
