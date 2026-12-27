import Foundation
import Darwin

// No actual board implementation, no SMC write symbols, no root-owned files
// and no access to the system's launchd or IOKit power notifications.
#if !CONTROL_TEST_BOARD || COOLING_DAEMON
#error("Tests must be built without hardware writes")
#endif
enum TestBoard {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static var lockPath:String { directory.appendingPathComponent("fan.lock").path }
    static var attached=true
    static var snapshot=CoolingSample(cpu:61,gpu:53,fanCount:2,speeds:[1490,1520],targets:[1500,1500],
        limits:[1350...5777,1350...5777],modes:[0,0],testMode:0,localLayout:true)
    static var lease:CoolingLease?
}
final class Board:CoolingDevice {
    init(local:Bool) { precondition(local) }
    func sample()->CoolingSample {
        TestBoard.snapshot.captured=Date()
        return TestBoard.snapshot
    }
    func verified(_ limits:[ClosedRange<Int>])->Bool { TestBoard.snapshot.limits==limits }
    func manual(_ lane:Int,_ enabled:Bool)->Bool {
        TestBoard.snapshot.modes[lane]=enabled ? 1:0
        return true
    }
    func set(_ lane:Int,rpm:Int)->Bool {
        TestBoard.snapshot.targets[lane]=rpm
        TestBoard.snapshot.speeds[lane]=rpm
        return true
    }
}
final class Journal:CoolingJournal {
    init(local:Bool) { precondition(local) }
    var pending:Bool { TestBoard.lease != nil }
    func read()->CoolingLease? { TestBoard.lease }
    func write(_ lease:CoolingLease)->Bool { TestBoard.lease=lease;return true }
    func clear()->Bool { TestBoard.lease=nil;return true }
}
func require(_ ok:Bool,line:Int = #line) {
    if !ok { print("FAIL shared backend at \(line)"); exit(1) }
}
require(getuid() != 0)
try FileManager.default.createDirectory(at:TestBoard.directory,withIntermediateDirectories:false)
defer {try? FileManager.default.removeItem(at:TestBoard.directory)}
let a=UUID(),b=UUID(),admin=UUID()
let service=FanService()
service.start()
func call(_ id:UUID, _ request:CoolingCommand, invalid:Data?=nil) -> CoolingReply {
    let sem=DispatchSemaphore(value:0)
    var received:CoolingReply?
    service.submit(id,request:invalid ?? (try! JSONEncoder().encode(request))) {
        received=$0
        sem.signal()
    }
    require(sem.wait(timeout:.now()+2) == .success)
    return received!
}
var demand = CoolingProfile()
demand.mode = .full
require(call(a,.apply(demand)) == .tracking)
require(!service.reserveRemoval(admin))
require(call(b,.check) == .occupied)
require(call(b,.release) == .occupied)
service.detach(b)
Thread.sleep(forTimeInterval:0.82)
require(call(a,.apply(demand)) == .tracking)
require(TestBoard.snapshot.targets == [5777,5777] && TestBoard.snapshot.modes == [1,1])
require(call(a,.release) == .automatic)
require(TestBoard.snapshot.free && TestBoard.lease==nil)
print("PASS shared daemon with simulated rotors, concurrent ownership, protected handoff, full speed and release")
require(service.reserveRemoval(admin))
require(call(b,.check) == .occupied)
service.detach(admin)
require(call(a,.check) == .probing)
service.detach(a)
require(service.reserveRemoval(admin))
require(TestBoard.snapshot.free && TestBoard.lease == nil)
service.detach(admin)
require(call(b,.check) == .probing)
require(call(b,.check,invalid:Data([0x00])) == .rejected)
require(TestBoard.snapshot.free && TestBoard.lease == nil)
require(call(a,.check,invalid:Data(count:CoolingWire.maxMessage+1)) == .rejected)
TestBoard.attached=false
require(call(a,.check) == .sensors)
TestBoard.attached=true
print("PASS removal interlock, owner disconnect, invalid request, size limit and absent power notification")
require(call(b,.check) == .probing)
Thread.sleep(forTimeInterval:6.35)
require(service.reserveRemoval(admin))
require(TestBoard.snapshot.free && TestBoard.lease==nil)
service.detach(admin)
require(call(a,.check) == .probing)
service.shutdown()
require(TestBoard.snapshot.free && TestBoard.lease==nil)
require(call(a,.check) == .occupied)
print("PASS dropped heartbeat and shutdown independently restore both simulated fans")
TestBoard.snapshot.modes=[1,1]
TestBoard.lease=CoolingLease(limits:TestBoard.snapshot.limits, original:[1500,1500], requested:TestBoard.snapshot.targets)
let restart=FanService()
restart.start()
require(restart.reserveRemoval(admin))
require(TestBoard.snapshot.free && TestBoard.lease == nil)
restart.shutdown()
print("PASS fresh service reconciles previous interrupted fan state before accepting removal")
