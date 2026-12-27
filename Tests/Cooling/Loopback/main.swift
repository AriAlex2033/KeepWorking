import Foundation
import Darwin

// Deliberately compiled without COOLING_DAEMON. There is no SMC write
// implementation in either test process and elevation is never requested.
final class SampleBoard: CoolingDevice {
    var v = CoolingSample(cpu:61,gpu:52,fanCount:2,speeds:[1490,1520],targets:[1500,1500],
                          limits:[1350...5777,1350...5777],modes:[0,0],testMode:0,localLayout:true)
    func sample() -> CoolingSample {
        v.captured = Date()
        return v
    }
    func verified(_ limits:[ClosedRange<Int>]) -> Bool { v.limits == limits }
    func manual(_ i:Int,_ on:Bool)->Bool { v.modes[i]=on ? 1:0; return true }
    func set(_ i:Int,rpm:Int)->Bool { v.targets[i]=rpm; v.speeds[i]=rpm; return true }
}
final class Journal: CoolingJournal {
    var claim:CoolingLease?
    var pending:Bool { claim != nil }
    func read()->CoolingLease? { claim }
    func write(_ lease:CoolingLease)->Bool { claim=lease; return true }
    func clear()->Bool { claim=nil; return true }
}
func verify(_ condition: Bool, _ message: String = "", line:Int = #line) {
    if !condition {
        FileHandle.standardError.write(Data("Loopback failed at \(line) \(message) errno=\(errno)\n".utf8))
        exit(1)
    }
}
guard geteuid() != 0 else { exit(99) }
if CommandLine.arguments.count > 1 {
    guard let fd = LocalCoolingWorker.connect(CommandLine.arguments) else { exit(73) }
    let board = SampleBoard(), journal = Journal()
    let worker = LocalCoolingWorker(fd:fd,board:board,journal:journal)
    let ok = worker.run()
    exit(ok && board.v.free && !journal.pending ? 0:74)
}

func checkConnection(_ scenario: Int) {
    let id = UUID()
    verify(mkdir(CoolingWire.directory(id),0o700)==0)
    let listen = CoolingWire.socketFD()
    defer {
        close(listen)
        unlink(CoolingWire.address(id))
        rmdir(CoolingWire.directory(id))
    }
    verify(CoolingWire.attach(listen,id:id,server:true))
    let child = Process()
    guard let hash = CoolingWire.hostHash(pid:getpid()) else { exit(72) }
    child.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
    child.arguments=["--session",id.uuidString,String(getuid()),String(getpid()),hash]
    try! child.run()
    var item = pollfd(fd:listen,events:Int16(POLLIN),revents:0)
    verify(poll(&item,1,4000)==1)
    let fd = accept(listen,nil,nil)
    verify(fd>=0 && CoolingWire.prepare(fd) && CoolingWire.peer(fd,uid:getuid(),pid:child.processIdentifier))
    func call(_ cmd:CoolingCommand) -> CoolingReply? {
        guard CoolingWire.send(cmd,to:fd) else { return nil }
        return CoolingWire.receive(CoolingReply.self,from:fd)
    }
    var full=CoolingProfile()
    full.mode = .full
    verify(call(.apply(full)) == .tracking)
    if scenario==0 {
        Thread.sleep(forTimeInterval:0.82)
        verify(call(.apply(full)) == .tracking)
        verify(call(.release) == .automatic)
    } else if scenario==2 {
        // No client heartbeat, helper must stop and release both on its own.
        Thread.sleep(forTimeInterval:5.8)
        verify(call(.apply(full))==nil)
    }
    close(fd)
    child.waitUntilExit()
    verify(child.terminationStatus==0, "child exit \(child.terminationStatus)")
}
for scenario in 0...2 { checkConnection(scenario) }
print("PASS • two signed user processes, FAN TEST BOARD ONLY. Peer identity, activation, acknowledgement, disconnect, expiry and restoration.")
