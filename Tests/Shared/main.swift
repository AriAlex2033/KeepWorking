import Foundation
import ServiceManagement

func require(_ ok: Bool, line: UInt = #line) {
    if !ok { print("FAIL shared control at line \(line)"); exit(1) }
}
func drain() {
    RunLoop.main.run(until:Date().addingTimeInterval(0.015))
}
final class Stub: NSObject, PowerChannel, PowerTransport {
    var remote:PowerChannel? { self }
    let lost:()->Void
    var ready = true
    var version = PowerBridge.protocolVersion
    var response: Int?
    var inactive = false
    var ended = false
    var hold = false
    var awaiting:((Int)->Void)?
    var holdReservation = false
    var reservation:((Bool)->Void)?
    init(lost:@escaping ()->Void) { self.lost=lost }
    func begin(reply:@escaping (Int,Bool)->Void) { reply(0,false) }
    func end(reply:@escaping (Int)->Void) { ended=true;reply(0) }
    func renew(reply:@escaping (Bool)->Void) { reply(!ended) }
    func recover(reply:@escaping (Int)->Void) { reply(0) }
    func prepareRemoval(reply:@escaping (Bool)->Void) {
        if holdReservation { reservation=reply } else { reply(ready) }
    }
    func handshake(reply:@escaping (Int)->Void) { reply(version) }
    func regulate(_ data:Data,reply:@escaping (Int)->Void) {
        guard let cmd = try? JSONDecoder().decode(CoolingCommand.self,from:data) else { require(false); return }
        if hold { awaiting=reply; return }
        if let response { reply(response); return }
        switch cmd {
        case .check:reply(Int(CoolingReply.testPassed.rawValue))
        case .release:reply(Int(CoolingReply.automatic.rawValue))
        case .apply:reply(Int(CoolingReply.tracking.rawValue))
        }
    }
    func invalidate() { inactive = true }
}

let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
defer { try? FileManager.default.removeItem(at:folder) }
let record = PowerRecord(rootState:folder.appendingPathComponent("test"))
try exerciseRelaunch(record)
if CommandLine.arguments.dropFirst()==["--simulated-client"] {
    try FileManager.default.removeItem(at:folder)
    exit(0)
}
require(PowerBridge.plist == "local.ari.LidStay.Control.plist")
require(SharedControl.map(.notFound) == .unregistered)
require(SharedControl.map(.notRegistered) == .unregistered)
require(SharedControl.map(.requiresApproval) == .needsApproval)
require(SharedControl.map(.enabled) == .enabled)
require(!SharedControl.validManifest(bundle:folder))
let daemon=folder.appendingPathComponent("Contents/Library/LaunchDaemons")
try FileManager.default.createDirectory(at:daemon,withIntermediateDirectories:true)
let plist=daemon.appendingPathComponent(PowerBridge.plist)
let data=try Data(contentsOf:URL(fileURLWithPath:"ControlHelper/"+PowerBridge.plist))
try data.write(to:plist)
require(SharedControl.validManifest(bundle:folder))
let wrong=String(decoding:data,as:UTF8.self).replacingOccurrences(of:"/KWControl",with:"/Wrong")
try Data(wrong.utf8).write(to:plist)
require(!SharedControl.validManifest(bundle:folder))
require(SharedControl.shared.status == .unavailable) // unsigned test build
print("PASS signed-only routing, both first-run states, integrity and manifest rejection")

var status = PowerHelperState.unregistered
var registrations=0, removals=0, reveals=0
var links=[Stub]()
var nextVersion=PowerBridge.protocolVersion
var allowRemoval=true
let native = PowerRegistration(status:{status},register:{
    registrations+=1
    status = .needsApproval
},unregister:{removals+=1;status = .unregistered})
let service = SharedControl(registration:native,connect:{ lost in
    let link=Stub(lost:lost)
    link.version=nextVersion
    link.ready=allowRemoval
    links.append(link)
    return link
},reveal:{reveals+=1})
let guardian=service.guardian(record:record)
var events=[String]()
let done:(PowerSessionResult)->Void = { result in
    switch result {
    case .finished:events.append("finished")
    case .cancelled:events.append("cancelled")
    case .error(let text):events.append(text)
    }
}
try guardian.start(recover:false,allowRegistration:false,completion:done)
require(!guardian.running && events.count==1 && registrations==0 && reveals==0 && links.isEmpty)
let early=SharedCoolingSession(service:service)
var refused=false
early.authorize { refused = $0 == .authorization }
require(refused && registrations==0 && links.isEmpty)
try guardian.start(recover:false,completion:done)
require(service.request() == .needsApproval)
require(service.request() == .needsApproval)
require(!guardian.running && events.last==PowerHelperState.needsApproval.key)
require(registrations==1 && reveals==1 && links.isEmpty)
print("PASS no interactive request from startup or a connection, one request for two features")
status = .enabled
service.refresh()
func fans() -> SharedCoolingSession {
    let client=SharedCoolingSession(service:service)
    var ok=false
    client.authorize { ok = $0 == nil }
    drain()
    require(ok)
    return client
}
for i in 0..<6 {
    let newGuardian=i%2==0 ? guardian:service.guardian(record:record)
    require(service.request() == .enabled)
    let fc=fans(), fanLink=links.last!
    try newGuardian.start(recover:false,completion:done)
    let powerLink=links.last!
    drain()
    require(newGuardian.ownsActiveSession && !powerLink.inactive && !fanLink.inactive)
    var got=[CoolingReply]()
    fc.transmit(.check) { got.append($0) }
    try newGuardian.heartbeat()
    drain()
    require(got==[.testPassed] && newGuardian.ownsActiveSession)
    if i%2==0 {
        fc.invalidate()
        require(fanLink.inactive && !powerLink.inactive)
        try newGuardian.requestStop()
        drain()
    } else {
        try newGuardian.requestStop()
        drain()
        require(powerLink.inactive && !fanLink.inactive)
        fc.transmit(.release) { got.append($0) }
        drain()
        require(got.last == .automatic)
        fc.invalidate()
    }
    require(powerLink.ended && powerLink.inactive && fanLink.inactive && !newGuardian.running)
    require(events.last=="finished" && registrations==1 && reveals==1)
}
print("PASS six repeat sessions, fresh clients, independent release in both orders, one system registration")
let fc=fans()
let activeFan=links.last!
try guardian.start(recover:false,completion:done)
let activePower=links.last!
drain()
status = .needsApproval
var revoked=false
fc.transmit(.check) { revoked = $0 == .authorization }
try guardian.heartbeat()
drain()
require(revoked && activeFan.inactive && activePower.ended && !guardian.running)
try guardian.start(recover:false,allowRegistration:false,completion:done)
require(links.last === activePower && !guardian.running && registrations==1 && reveals==1)
print("PASS revoked grant stops both leases and cannot auto-register on restart")
status = .enabled
nextVersion = 0
let mismatch=SharedCoolingSession(service:service)
var bad=false
mismatch.authorize { bad = $0 == .disconnected }
drain()
require(bad && links.last!.inactive)
nextVersion=PowerBridge.protocolVersion
let invalid=fans()
links.last!.response=1000
bad=false
invalid.transmit(.check) { bad = $0 == .disconnected }
drain()
require(bad)
invalid.invalidate()
let lost=fans()
let held=links.last!
held.hold=true
var deliveries=[CoolingReply]()
lost.transmit(.check) { deliveries.append($0) }
held.lost()
held.lost()
drain()
held.awaiting?(1)
drain()
require(deliveries==[.disconnected] && held.inactive)
let cancelled=fans()
let late=links.last!
late.hold=true
cancelled.transmit(.check) { _ in require(false) }
cancelled.invalidate()
late.awaiting?(1)
late.lost()
drain()
print("PASS stale response, lost XPC, duplicate callback, cancellation, protocol mismatch and unknown reply")
var removed:Bool?
allowRemoval=false
guardian.uninstallHelper { removed=$0 }
drain()
require(removed==false && removals==0)
allowRemoval=true
guardian.uninstallHelper { removed=$0 }
drain()
require(removed==true && service.state == .unregistered && removals==1)
require(service.request() == .needsApproval && registrations==2 && reveals==2)
let before=links.count
guardian.uninstallHelper { removed=$0 }
require(removed==true && service.state == .unregistered && removals==2 && links.count==before)
print("PASS removal blocked during work, single removal, explicit re-enrollment and unapproved removal")
var pendingStatus = PowerHelperState.unregistered
var pendingOpens = 0
let pendingService = SharedControl(registration:.init(status:{pendingStatus},register:{
    pendingStatus = .needsApproval
    throw NSError(domain:"SMAppServiceErrorDomain",code:1)
},unregister:{}),connect:{_ in require(false);return nil},reveal:{pendingOpens+=1})
require(pendingService.request() == .needsApproval && pendingService.failure == nil && pendingOpens == 1)
require(pendingService.request() == .needsApproval && pendingService.failure == nil && pendingOpens == 1)
pendingStatus = .enabled
pendingService.refresh()
require(pendingService.request() == .enabled && pendingOpens == 1)
print("PASS macOS 27 first registration with pending approval is actionable, not a setup error")
var refusedRequests = 0
let denied = SharedControl(registration:.init(status:{.unregistered},register:{refusedRequests+=1;throw PowerReply.failed},unregister:{}),connect:{_ in require(false);return nil},reveal:{require(false)})
require(denied.request() == .unregistered && denied.failure != nil)
require(denied.request() == .unregistered && refusedRequests == 1)
print("PASS registration error stays visible, never falls back to a password prompt")

// Exercise the actual Objective-C serialization used by the two leases. An
// anonymous listener is in-process and never registers a service with launchd.
final class TestListener:NSObject, NSXPCListenerDelegate {
    func listener(_ listener:NSXPCListener,shouldAcceptNewConnection connection:NSXPCConnection) -> Bool {
        connection.exportedInterface=NSXPCInterface(with:PowerChannel.self)
        connection.exportedObject=Stub(lost:{})
        connection.resume()
        return true
    }
}
final class AnonymousLink:PowerTransport {
    let channel:NSXPCConnection
    let remote:PowerChannel?
    init(endpoint:NSXPCListenerEndpoint,lost:@escaping ()->Void) {
        let c=NSXPCConnection(listenerEndpoint:endpoint)
        c.remoteObjectInterface=NSXPCInterface(with:PowerChannel.self)
        c.interruptionHandler=lost
        c.invalidationHandler=lost
        c.resume()
        channel=c
        remote=c.remoteObjectProxyWithErrorHandler { _ in lost() } as? PowerChannel
    }
    func invalidate() {channel.invalidate()}
}
func awaitResult(_ check:()->Bool,line:UInt = #line) {
    let start=Date()
    while !check() && Date().timeIntervalSince(start)<3 { drain() }
    require(check(),line:line)
}
// Simulate a daemon that outlives the bundle on disk. No SMAppService
// operation is reachable from these injected registrations and transports.
do {
    require(PowerBridge.protocolVersion >= 3)
    var grant = PowerHelperState.unregistered
    var version = 1, updates = 0, installs = 0
    var grantAfter = PowerHelperState.enabled
    var rebootedVersion = PowerBridge.protocolVersion
    var peers = [Stub]()
    var stopped: ((Error?)->Void)?
    var answers = [Bool]()
    let updater = SharedControl(registration:.init(status:{grant},register:{
        require(grant == .unregistered)
        installs += 1
        grant = grantAfter
        version = rebootedVersion
    },unregister:{require(false)}),connect:{lost in
        let peer = Stub(lost:lost)
        peer.version = version
        peer.holdReservation = true
        peers.append(peer)
        return peer
    },reveal:{require(false)},unregisterForUpdate:{done in
        require(grant == .enabled && peers.last?.inactive == false)
        updates += 1
        stopped = done
    })
    func start() {
        updater.refreshInstalledHelper { ok in
            require(Thread.isMainThread)
            answers.append(ok)
        }
    }
    for unavailable in [PowerHelperState.unavailable,.unregistered,.needsApproval] {
        grant = unavailable
        start()
    }
    require(answers == [false,false,false] && peers.isEmpty)
    grant = .enabled
    for v in [0,PowerBridge.protocolVersion,PowerBridge.protocolVersion+1] {
        let count = answers.count
        version = v
        start()
        awaitResult { answers.count == count+1 }
        require(answers.last == (v == PowerBridge.protocolVersion) && peers.last?.inactive == true && peers.last?.reservation == nil)
    }
    version = 1
    func reserve() -> Stub {
        start()
        let peer = peers.last!
        awaitResult { peer.reservation != nil }
        return peer
    }
    let busy = reserve()
    busy.reservation?(false)
    drain()
    require(busy.inactive && answers.last == false)
    let lostPeer = reserve()
    lostPeer.lost()
    drain()
    require(lostPeer.inactive && answers.last == false)
    let revokedPeer = reserve()
    grant = .needsApproval
    revokedPeer.reservation?(true)
    drain()
    require(revokedPeer.inactive && answers.last == false)
    grant = .enabled
    let old = reserve()
    let count = peers.count
    start()
    lostPeer.reservation?(true)
    drain()
    require(peers.count == count && updates == 0 && installs == 0 && answers.last == false)
    let original = answers.count
    old.reservation?(true)
    old.reservation?(true)
    awaitResult { updates == 1 }
    old.lost()
    drain()
    require(!old.inactive && installs == 0 && answers.count == original)
    grant = .unregistered
    stopped?(nil)
    stopped?(nil)
    awaitResult { answers.count == original+1 }
    require(answers.last == true && old.inactive && peers.count == count+1 && peers.last?.inactive == true)
    require(updates == 1 && installs == 1 && updater.state == .enabled)
    for branch in 0...2 {
        version = 2
        stopped = nil
        let peer = reserve()
        let before = answers.count
        peer.reservation?(true)
        awaitResult { stopped != nil }
        if branch == 0 {
            stopped?(PowerReply.failed)
        } else {
            grant = .unregistered
            rebootedVersion = 1
            if branch == 2 { grantAfter = .needsApproval }
            stopped?(nil)
        }
        awaitResult { answers.count == before+1 }
        require(answers.last == false && updates == 2 + branch && installs == 1 + branch)
    }
    require(updater.state == .needsApproval)
    print("PASS idle-only helper upgrade, fresh handshake, busy and revoked grants, late replies, duplicate calls and failed restart")
}
let listener=NSXPCListener.anonymous()
let server=TestListener()
listener.delegate=server
listener.resume()
let real=SharedControl(registration:.init(status:{.enabled},register:{require(false)},unregister:{require(false)}),connect:{
    AnonymousLink(endpoint:listener.endpoint,lost:$0)
},reveal:{require(false)})
let gp=real.guardian(record:record), cf=SharedCoolingSession(service:real)
var connected:Bool?,verified:Bool?
cf.authorize { connected = $0 == nil }
try gp.start(recover:false,completion:{ if case .finished = $0 {verified=true} else {verified=false} })
awaitResult { gp.ownsActiveSession && connected == true }
var answer:CoolingReply?
cf.transmit(.apply(CoolingProfile())) { answer=$0 }
try gp.heartbeat()
awaitResult { answer == .tracking }
try gp.requestStop()
awaitResult { verified == true }
cf.transmit(.release) { answer=$0 }
awaitResult { answer == .automatic }
cf.invalidate()
listener.invalidate()
print("PASS native NSXPC serialization using separate user-mode connections, simultaneous power/fan operations and ordered release")

// First-use registration is automatic. Approval stays exclusively with macOS.
// Two clicks from one combined work mode must each run once after one approval.
do {
    var nativeStatus:PowerHelperState = .unregistered
    var now=Date(timeIntervalSince1970:1_800_000_000)
    var enrollments=0, panels=0, starts=0, fans=0
    let automatic = SharedControl(registration:.init(status:{nativeStatus},register:{
        enrollments+=1
        nativeStatus = .needsApproval
        throw NSError(domain:"SMAppServiceErrorDomain",code:1)
    },unregister:{}),connect:{_ in require(false);return nil},reveal:{
        require(enrollments==1)
        panels+=1
    },now:{now})
    require(automatic.request(.awake) { starts+=1 } == .needsApproval)
    require(automatic.request(.fan) { fans+=1 } == .needsApproval)
    require(panels==1 && enrollments==1 && automatic.waiting.count==2)
    automatic.refresh()
    drain()
    require(starts==0 && fans==0 && automatic.failure==nil)
    nativeStatus = .enabled
    automatic.refresh()
    automatic.refresh()
    drain()
    require(starts==1 && fans==1 && automatic.waiting.isEmpty)
    require(automatic.request(.awake) { require(false) } == .enabled)
    require(automatic.request(.fan) { require(false) } == .enabled)
    automatic.refresh()
    drain()
    require(panels==1 && enrollments==1 && starts==1 && fans==1)
    print("PASS register before opening System Settings, one confirmation continues both explicit intents once")
    nativeStatus = .needsApproval
    automatic.request(.awake) { require(false) }
    automatic.request(.fan) { require(false) }
    automatic.cancel(.awake)
    require(automatic.waiting==[.fan])
    nativeStatus = .enabled
    automatic.refresh()
    automatic.cancelAll()
    drain()
    require(!automatic.isWaiting)
    for jump in [90.0,-0.1,200.0] {
        nativeStatus = .needsApproval
        automatic.request(.fan) { require(false) }
        now=now.addingTimeInterval(jump)
        nativeStatus = .enabled
        automatic.refresh()
        drain()
        require(!automatic.isWaiting)
    }
    nativeStatus = .needsApproval
    automatic.request(.fan) { require(false) }
    automatic.request(.fan) { fans+=1 }
    nativeStatus = .enabled
    automatic.refresh()
    drain()
    require(fans==2)
    nativeStatus = .needsApproval
    automatic.request(.awake) { require(false) }
    nativeStatus = .unregistered
    automatic.refresh()
    require(!automatic.isWaiting && enrollments==1)
    nativeStatus = .enabled
    automatic.refresh()
    drain()
    require(enrollments==1 && starts==1 && fans==2)
    print("PASS canceled, outdated, superseded, clock-jump and removed intents never resume")
}
