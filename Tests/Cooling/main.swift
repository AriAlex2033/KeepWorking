import Foundation
import CoreGraphics

private var assertions = 0
private func check(_ require: @autoclosure () -> Bool, _ message: String = "", line: Int = #line) {
    assertions += 1
    if !require() { fatalError("Cooling test line \(line) \(message)") }
}

let range = 1350...5777
let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
let duo = [range, 1500...5900]

final class SimulatedBoard: CoolingDevice {
    var state = CoolingSample(captured: now, cpu: 66, gpu: 62, fanCount: 2, speeds: [1400,1550],
                              targets: [1500,1800], limits: duo, modes: [0,0], testMode: 0)
    var allow = true
    var expected = duo
    var writeFailure: Int?
    var delayedLane: Int?
    var delayedPending = false
    var preventRelease = false
    var requiresHandoff = false
    var handoffDelay: TimeInterval = 0
    var modeWrites = [Int]()
    var demandWrites = [[Int]]()
    var handoffs = [Bool]()
    var refuseClear = false
    func handoff(_ enable: Bool) -> Bool {
        handoffs.append(enable)
        guard requiresHandoff, state.automaticLanes, enable || !refuseClear else { return false }
        state.testMode = enable ? 1:0
        if enable { state.captured = state.captured.addingTimeInterval(handoffDelay) }
        if !enable { state.modes = [3,3] }
        return true
    }
    var writes = 0
    func sample() -> CoolingSample { state }
    func verified(_ ranges: [ClosedRange<Int>]) -> Bool { allow && ranges == expected }
    func manual(_ lane: Int, _ enabled: Bool) -> Bool {
        writes += 1
        modeWrites.append((enabled ? 1 : -1) * (lane + 1))
        if enabled && requiresHandoff && state.modes[lane] == 3 { return false }
        if lane == delayedLane {
            if enabled { delayedPending=true; return false }
            delayedPending=false
        }
        if !enabled && preventRelease { return false }
        state.modes[lane] = enabled ? 1 : 0
        return true
    }
    func set(_ lane: Int, rpm: Int) -> Bool {
        writes += 1
        guard writeFailure != lane, state.limits[lane].contains(rpm) else { return false }
        demandWrites.append([lane,rpm])
        state.targets[lane] = rpm
        return true
    }
}

final class MemoryLease: CoolingJournal {
    var record: CoolingLease?
    var failWrite = false
    var pending: Bool { record != nil }
    func read() -> CoolingLease? { record }
    func write(_ claim: CoolingLease) -> Bool {
        if failWrite { return false }
        record = claim
        return true
    }
    func clear() -> Bool { record = nil; return true }
}

func testCurves() {
    check(CoolingProfile.shared(duo) == 1500...5777)
    check(CoolingProfile.shared([1200...1500,1600...2000]) == nil)
    for i in 0..<5 {
        let curve = CoolingCurve.preset(i, in: 1000...6000)
        for (j, percent) in CoolingCurve.presetValues[i].enumerated() {
            check(curve.rpm(at: 40 + Double(j)*10) == 1000 + Double(percent)*50)
        }
        check(curve.rpm(at: -20) == curve.points.first!.rpm)
        check(curve.rpm(at: 120) == 6000)
        var y = 0.0
        for degree in 200...1100 {
            let next = curve.rpm(at: Double(degree)/10)
            check(next >= y && next <= 6000)
            y = next
        }
    }
    var c = CoolingCurve(points: [
        .init(temperature: 35, rpm: 1000, kind: .line), .init(temperature: 85, rpm: 6000)
    ])
    check(c.rpm(at: 60) == 3500)
    c.points[0].kind = .bezier
    c.points[0].right = CGPoint(x: 999, y: -2500)
    c.points[1].kind = .bezier
    c.points[1].left = CGPoint(x: 0, y: 24000)
    c.normalize(in: range)
    check(c.handles(at: 0).right == CGPoint(x: 60,y: 1350))
    check(c.handles(at: 1).left == CGPoint(x: 60,y: 5777))
    c.points[0].right = CGPoint(x: 36, y: 4500)
    c.points[1].left = CGPoint(x: 78, y: 5100)
    // Sample the parametric Bezier at t=0.5, then invert its non-linear x.
    let x = 462.0 / 8
    let y = 35927.0 / 8
    check(abs(c.rpm(at: x) - y) < 0.001)
    var bad = CoolingProfile()
    bad.curves[0].points[1].rpm = .nan
    check(!bad.wellFormed)
    bad.curves[0].points[1].rpm = 20
    check(!bad.wellFormed)
    bad.curves = []
    check(!bad.wellFormed)
    var p = CoolingProfile()
    p.mode = .full
    check(p.requested(at: 55, ranges: duo) == [5777,5900])
    p.mode = .fixed
    p.fixed = [1300,5850]
    check(p.requested(at: 55, ranges: duo) == [1500,1500])
    p.linked = false
    check(p.requested(at: 55, ranges: duo) == [1350,5850])
    check(CoolingResponse.fast.limitingDrop(from: 5900, to: 1000, over: 1) == 5550)
    check(CoolingResponse.gentle.limitingDrop(from: 5900, to: 1000, over: 1) == 5810)
    check(CoolingResponse.gentle.limitingDrop(from: 1000, to: 5900, over: 1) == 5900)
}

func testController() {
    let suite = "local.ari.LidStay.Tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let cooling = CoolingController(defaults: defaults, monitoring: false)
    check(!cooling.canControl && cooling.mode == .automatic)
    var p = cooling.preset(4)
    p.name = "Custom"
    check(cooling.save(p))
    check(cooling.saved == [p])
    check(!cooling.replaceProfiles([p,p]))
    check(cooling.saved == [p])
    var rejected = p
    rejected.curves[0].points.removeAll()
    check(!cooling.save(rejected))
    let second = CoolingController(defaults: defaults, monitoring: false)
    check(second.saved == [p])
    second.remove(p.id)
    check(second.saved.isEmpty)
    cooling.applyPreset(3)
    check(cooling.draft.name == "视频创作")
    cooling.fullSpeed()
    check(cooling.mode == .automatic)
    cooling.automatic()
    cooling.shutdown()
    second.shutdown()
    check(CoolingReader.temperatureReading(40) == nil)
    check(CoolingReader.temperatureReading(40, aggregate: true) == 40)
    check(CoolingReader.temperatureReading(1.90) == nil)
    check(CoolingReader.temperatureReading(.infinity) == nil)
    check(CoolingReader.temperatureReading(75.16) == 75.16)
}

func testSafety() {
    let device = SimulatedBoard(), journal = MemoryLease()
    let controller = CoolingRegulator(device, journal)
    var full = CoolingProfile()
    full.mode = .full
    check(device.state.temperature(.average) == 64)
    check(device.state.temperature(.hotspot) == 66)
    device.allow = false
    check(!controller.refresh(full, now: now) && device.writes == 0)
    device.allow = true
    device.state.modes = [1,0]
    check(!controller.refresh(full, now: now) && device.writes == 0)
    device.state.modes = [0,0]
    device.state.testMode = 1
    check(!controller.refresh(full, now: now) && device.writes == 0)
    device.state.testMode = 0
    check(!controller.refresh(full, now: now.addingTimeInterval(5)) && device.writes == 0)
    journal.failWrite = true
    check(!controller.refresh(full, now: now) && device.writes == 0)
    journal.failWrite = false
    device.writeFailure = 1
    check(!controller.refresh(full, now: now))
    check(!journal.pending && device.state.modes == [0,0])
    device.writeFailure = nil
    check(controller.refresh(full, now: now))
    check(device.state.targets == [5777,5900] && device.state.modes == [1,1])
    let writes = device.writes
    check(controller.refresh(full, now: now.addingTimeInterval(1)) && device.writes == writes)
    device.state.gpu = nil
    check(!controller.refresh(full, now: now.addingTimeInterval(2)))
    check(device.state.modes == [0,0] && !journal.pending)
    device.state.gpu = 52
    check(controller.refresh(full, now: now))
    controller.watchdog(now: now.addingTimeInterval(6), pressure: .nominal)
    check(device.state.modes == [0,0] && !controller.active)
    check(controller.refresh(full, now: now))
    controller.watchdog(now: now, pressure: .critical)
    check(device.state.modes == [0,0] && !controller.active)
    check(controller.refresh(full, now: now))
    device.preventRelease = true
    check(!controller.release() && journal.pending)
    device.preventRelease = false
    let restarted = CoolingRegulator(device, journal)
    restarted.watchdog(now: now, pressure: .nominal)
    check(device.state.modes == [0,0] && !journal.pending)
    check(restarted.refresh(full, now: now))
    device.state.targets[1] = 3300
    check(!restarted.refresh(full, now: now.addingTimeInterval(1)))
    check(device.state.modes == [0,1] && device.state.targets[1] == 3300)
    device.state.modes = [0,0]
    check(restarted.refresh(full, now: now))
    for second in 1...10 {
        device.state.captured = now.addingTimeInterval(Double(second))
        check(restarted.refresh(full, now: device.state.captured))
    }
    device.state.captured = now.addingTimeInterval(11)
    check(!restarted.refresh(full, now: device.state.captured))
    check(device.state.modes == [0,0] && !journal.pending)
}

testCurves()
testController()
testSafety()


private func dualBoard(at clock:Date = now) -> SimulatedBoard {
    let result = SimulatedBoard()
    result.expected = [range,range]
    result.state.limits = [range,range]
    result.state.localLayout = true
    result.state.captured = clock
    return result
}

func testTrial() {
    var full = CoolingProfile()
    full.mode = .full
    check(CoolingCapability.candidate([range,range],machine:"Mac16,5",build:"26B131"))
    check(!CoolingCapability.candidate([range,range],machine:"Mac16,5",build:"26B132"))
    check(!CoolingCapability.candidate([range,range],machine:"Mac16,4",build:"26B131"))
    check(!CoolingCapability.candidate(duo,machine:"Mac16,5",build:"26B131"))
    for mode in 0...15 {
        let b = dualBoard(), j = MemoryLease()
        let trial = CoolingTrial(b,journal:j)
        func step(_ t:Double, _ request:CoolingCommand = .apply(full)) -> CoolingReply {
            b.state.captured = now.addingTimeInterval(t)
            return trial.step(request,at:b.state.captured)
        }
        switch mode {
        case 0:
            check(step(0,.check) == .probing)
            check(b.state.targets == [1950,2250])
            check(step(1,.check) == .probing)
            b.state.speeds = [1650,1750]
            check(step(2,.check) == .testPassed)
            check(step(3) == .disconnected)
        case 1:
            check(step(0) == .responding)
            check(b.demandWrites == [[0,5777],[1,5777]] && b.modeWrites == [1,2])
            b.state.speeds = [1950,2240]
            check(step(1.5) == .responding)
            check(b.state.targets == [5777,5777])
            b.state.speeds = [5730,5750]
            check(step(3) == .tracking)
            var fixed = CoolingProfile()
            fixed.mode = .fixed
            fixed.linked = false
            fixed.fixed = [5700,5650]
            check(step(4.5,.apply(fixed)) == .tracking)
            check(b.state.targets == fixed.fixed)
            b.state.cpu = 108
            check(step(6,.apply(fixed)) == .limited)
            check(b.state.targets == [5777,5777])
            check(step(7.5,.release) == .automatic)
        case 2:
            b.state.localLayout = false
            check(step(0) == .sensors && b.writes == 0)
        case 3:
            b.state.gpu = nil
            check(step(0) == .sensors && b.writes == 0)
        case 4:
            b.state.testMode = 1
            check(step(0) == .occupied && b.writes == 0)
            b.state.testMode = 0
        case 5:
            b.state.modes = [1,0]
            check(step(0) == .occupied && b.writes == 0)
            b.state.modes = [0,0]
        case 6:
            b.writeFailure = 1
            check(step(0) == .targetDenied)
        case 7:
            check(step(0) == .responding)
            b.state.speeds = [5777,1600] // A single stalled lane fails the pair.
            for t in 1...10 { check(step(Double(t)) == .responding) }
            check(step(11) == .stalled)
        case 8:
            check(step(0) == .responding)
            check(step(6) == .disconnected)
        case 9:
            check(step(0) == .responding)
            b.state.pressure = .serious
            check(step(1.5) == .sensors)
        case 10:
            check(step(0) == .responding)
            b.preventRelease = true
            b.state.speeds = b.state.targets
            check(step(1,.release) == .restoreFailed && j.pending)
            b.preventRelease = false
            check(CoolingRegulator(b,j,guardedSession:true).release())
        case 11:
            b.state.cpu = 108
            check(step(0) == .responding && b.state.targets == [5777,5777])
            b.state.speeds = [2150,2323]
            check(step(1.5) == .responding)
            check(step(2,.release) == .automatic)
        case 12:
            var bad=full
            bad.fixed = [-1,-1]
            check(step(0,.apply(bad)) == .rejected && b.writes==0)
        case 13:
            check(step(0) == .responding)
            check(step(0.1,.release) == .automatic)
        case 14:
            var curve = CoolingProfile()
            curve.adapt(to:b.state.limits)
            check(step(0,.apply(curve)) == .responding)
            b.state.speeds=b.state.targets
            check(step(1,.apply(curve)) == .tracking)
            check(b.state.targets == curve.requested(at:66,ranges:b.state.limits))
            b.state.speeds=b.state.targets
            check(step(2,.apply(curve)) == .tracking)
            b.state.cpu = 79
            check(step(3,.apply(curve)) == .responding)
            check(b.state.targets == curve.requested(at:79,ranges:b.state.limits))
            check(step(4,.release) == .automatic)
        default:
            check(step(0) == .responding)
            b.state.cpu = nil
            check(step(1) == .sensors)
        }
        check(!j.pending && b.state.free,"unreleased trial \(mode)")
    }
}

func testTransport() {
    let id = UUID()
    check(mkdir(CoolingWire.directory(id),0o700)==0)
    defer {
        unlink(CoolingWire.address(id))
        rmdir(CoolingWire.directory(id))
    }
    let server = CoolingWire.socketFD(), client = CoolingWire.socketFD()
    defer { close(server); close(client) }
    check(CoolingWire.attach(server,id:id,server:true))
    check(CoolingWire.prepare(client) && CoolingWire.attach(client,id:id,server:false))
    let peer = accept(server,nil,nil)
    check(peer>=0 && CoolingWire.prepare(peer))
    defer { close(peer) }
    check(CoolingWire.peer(client,uid:getuid(),pid:getpid()))
    check(CoolingWire.peer(peer,uid:getuid(),pid:getpid()))
    check(!CoolingWire.peer(peer,uid:getuid(),pid:getpid()+1))
    check(!CoolingWire.peer(peer,uid:getuid()+1))
    let profile = CoolingProfile()
    check(CoolingWire.send(CoolingCommand.apply(profile),to:client))
    guard case .apply(let read)? = CoolingWire.receive(CoolingCommand.self,from:peer) else { fatalError("Invalid frame") }
    check(read==profile)
    check(CoolingWire.send(CoolingReply.probing,to:peer))
    check(CoolingWire.receive(CoolingReply.self,from:client) == .probing)
    var tooLarge = UInt32(CoolingWire.maxMessage+1).bigEndian
    check(write(peer,&tooLarge,4)==4)
    check(CoolingWire.receive(CoolingReply.self,from:client) == nil)
    shutdown(peer,SHUT_RDWR)
    // A successful send can still be buffered when its peer has disconnected.
    // A reply, not a local write, is required for an acknowledged command.
    _ = CoolingWire.send(CoolingCommand.check,to:client)
    check(CoolingWire.receive(CoolingReply.self,from:client) == nil)
    shutdown(client,SHUT_WR)
    check(!CoolingWire.send(CoolingCommand.check,to:client))
    check(!AuthorizedCoolingSession.intact(URL(fileURLWithPath:"/usr/bin/true")))
}

testTrial()
func testParkedFans() {
    var full = CoolingProfile()
    full.mode = .full
    let request = CoolingCommand.apply(full)
    for m in [[3,3],[0,3],[3,0],[0,0]] {
        for rotating in [false,true] {
            let b = dualBoard(), j = MemoryLease()
            b.state.modes = m
            if !rotating { b.state.speeds = [0,0]; b.state.targets = [0,0] }
            let t = CoolingTrial(b,journal:j)
            check(b.state.free && t.step(.check,at:now) == .probing)
            b.state.speeds = b.state.targets
            check(t.step(.check,at:now.addingTimeInterval(1)) == .testPassed)
            check(b.handoffs.isEmpty && b.state.free && !j.pending)
        }
    }
    for m in [[1,3],[3,2],[3,4],[3],[],[0,1]] {
        let b = dualBoard(), j = MemoryLease()
        b.state.modes = m
        check(!b.state.free)
        check(CoolingTrial(b,journal:j).step(request,at:now).failed)
        check(!j.pending && b.writes == 0 && b.handoffs.isEmpty)
    }
    for scenario in 0...15 {
        let b = dualBoard(), j = MemoryLease()
        b.requiresHandoff = true
        b.state.modes = scenario == 0 ? [0,3] : [3,3]
        b.state.speeds = [0,0]
        b.state.targets = [0,0]
        let t = CoolingTrial(b,journal:j)
        func beat(_ n:Double, _ cmd:CoolingCommand? = nil) -> CoolingReply {
            b.state.captured = now.addingTimeInterval(n)
            return t.step(cmd ?? (scenario == 13 ? .check : request),at:b.state.captured)
        }
        if scenario == 15 {
            b.state.modes = [0,0]
            // A warm, automatic pair can park before the first target.
            b.handoffDelay = 2.5
            check(beat(0) == .starting && b.state.testMode == 1 && b.writes == 0)
            b.state.modes = [3,3]
            for delay in [3.0,6.0,9.0,10.0] { check(beat(delay) == .starting) }
            b.state.modes = [0,0]
            b.state.speeds = [1350,1458]
            check(beat(11) == .responding && b.state.modes == [1,1])
            check(beat(12,.release) == .automatic && b.state.free && !j.pending)
            continue
        }
        if scenario == 9 {
            b.state.testMode = 1
            check(beat(0) == .occupied && b.handoffs.isEmpty && b.writes == 0)
            continue
        }
        if scenario == 10 {
            j.failWrite = true
            check(beat(0) == .recordFailed && b.handoffs.isEmpty && b.writes == 0)
            continue
        }
        let waiting:CoolingReply = scenario == 13 ? .probing : .starting
        check(beat(0) == waiting && j.record?.ownsHandoff == true && b.state.testMode == 1)
        check(beat(1.5) == waiting && b.state.automaticLanes)
        switch scenario {
        case 1:
            check(beat(2,.release) == .automatic)
        case 2:
            check(beat(7) == .disconnected)
        case 3:
            for n in [3.0,6.0,8.0] { check(beat(n) == waiting) }
            check(beat(9) == .modeDenied)
        case 4:
            b.state.pressure = .serious
            check(beat(2).failed)
        case 5:
            b.refuseClear = true
            check(beat(2,.release) == .restoreFailed && j.pending)
            b.refuseClear = false
            check(CoolingRegulator(b,j,guardedSession:true).release())
        case 6:
            check(CoolingRegulator(b,j,guardedSession:true).release())
        case 14:
            b.state.modes = [0,0]
            b.state.speeds = [1350,150]
            for n in [3.0,6.0,9.0,12.0,15.0] { check(beat(n) == waiting && b.state.automaticLanes) }
            check(beat(16) == .stalled)
        default:
            b.state.modes = [0,0]
            check(beat(3) == waiting && b.state.automaticLanes)
            b.state.speeds = [850,955]
            check(beat(3.5) == waiting && b.state.automaticLanes)
            b.state.speeds = [1360,1430]
            check(beat(4) == (scenario == 13 ? .probing:.responding) && b.state.modes == [1,1] && b.state.testMode == 1)
            if scenario == 7 {
                check(CoolingRegulator(b,j,guardedSession:true).release())
            } else if scenario == 13 {
                b.state.speeds = b.state.targets
                check(beat(6) == .testPassed && b.state.free && b.handoffs == [true,false])
            } else {
                b.state.speeds = b.state.targets
                check(beat(6) == .tracking && b.state.modes == [1,1] && b.handoffs == [true])
                check(j.record?.waitingForLanes != true && b.state.testMode == 1)
                check(b.modeWrites == [1,2] && b.demandWrites == [[0,5777],[1,5777]])
                if scenario == 11 || scenario == 12 {
                    if scenario == 11 { check(beat(7,.release) == .automatic) }
                    else { check(CoolingRegulator(b,j,guardedSession:true).release()) }
                    check(!j.pending && b.state.free && b.handoffs == [true,false])
                    continue
                }
                check(beat(8) == .tracking && b.state.targets == [5777,5777])
                b.state.speeds = b.state.targets
                check(beat(10) == .tracking && j.record?.ownsHandoff == true)
                if scenario == 8 { b.state.gpu = nil; check(beat(11).failed) }
                else { check(beat(11,.release) == .automatic) }
            }
        }
        check(!j.pending && b.state.free && b.state.testMode == 0 && b.handoffs.last == false)
    }
    // Only retry lanes that returned to automatic. The other fan must
    // never be released or receive a diagnostic target during a repair.
    for scenario in 0...8 {
        let b = dualBoard(), j = MemoryLease()
        b.requiresHandoff = true
        let t = CoolingTrial(b,journal:j)
        func tick(_ seconds:Double, _ cmd:CoolingCommand? = nil) -> CoolingReply {
            b.state.captured = now.addingTimeInterval(seconds)
            return t.step(cmd ?? request,at:b.state.captured)
        }
        check(tick(0) == .starting && b.handoffs == [true] && b.writes == 0)
        check(tick(0.25) == .responding && b.state.targets == [5777,5777])
        b.state.speeds = b.state.targets
        for n in 1...165 { check(tick(Double(n)) == .tracking) }
        check(b.modeWrites == [1,2] && b.demandWrites == [[0,5777],[1,5777]])
        b.state.modes = [0,1]
        b.state.targets[0] = 1350
        switch scenario {
        case 0:
            check(tick(166) == .tracking && b.modeWrites == [1,2,1])
            check(b.demandWrites == [[0,5777],[1,5777],[0,5777]])
            b.state.modes = [1,0]
            check(tick(167) == .tracking && b.modeWrites == [1,2,1,2])
            b.state.modes = [0,0]
            check(tick(168) == .refused)
        case 1:
            b.state.modes = [3,1]
            b.state.speeds[0] = 0
            for n in 166...171 {
                check(tick(Double(n)) == .resuming && b.modeWrites == [1,2] && b.handoffs == [true])
                check(b.state.targets[1] == 5777 && b.state.modes[1] == 1)
            }
            b.state.modes = [0,1]
            b.state.speeds[0] = 1400
            check(tick(172) == .responding && b.modeWrites == [1,2,1])
            check(b.state.targets == [5777,5777])
            check(tick(173,.release) == .automatic)
        case 2:
            b.state.modes = [3,3]
            b.state.testMode = 0
            check(tick(166) == .resuming && b.modeWrites == [1,2])
            b.state.modes = [0,0]
            check(tick(167) == .tracking && b.demandWrites.suffix(2) == [[0,5777],[1,5777]])
            check(tick(168,.release) == .automatic)
        case 3:
            b.state.cpu = 98
            check(tick(166) == .refused && b.modeWrites == [1,2,-2])
        case 4:
            b.state.pressure = .serious
            check(tick(166).failed && b.modeWrites == [1,2,-2])
        case 5:
            b.state.targets[1] = 2900
            check(tick(166).failed && b.modeWrites == [1,2] && b.state.targets[1] == 2900)
            check(j.pending && b.state.testMode == 1)
            b.state.modes = [0,0]
            check(CoolingRegulator(b,j,guardedSession:true).release())
        case 6:
            b.state.modes = [3,3]
            check(tick(166) == .resuming)
            check(tick(167,.release) == .automatic)
        case 7:
            check(tick(166,.check) == .rejected)
        default:
            b.state.modes = [0,0]
            var curve = CoolingProfile()
            curve.adapt(to:b.state.limits)
            check(tick(166,.apply(curve)) == .tracking)
            check(b.state.targets == [5597,5597] && b.handoffs == [true])
            for n in 167...346 {
                b.state.cpu = n % 4 == 0 ? 85:63
                b.state.speeds = b.state.targets
                let phase = tick(Double(n),.apply(curve))
                check(phase == .responding || phase == .tracking || phase == .limited)
                check(b.state.modes == [1,1] && b.modeWrites == [1,2,1,2] && b.handoffs == [true])
            }
            check(tick(347,.release) == .automatic)
        }
        check(b.state.free && !j.pending && b.handoffs.last == false)
    }
    print("PASS parked fans, zero RPM, mixed modes, direct and delayed handoff, interrupted acquisition, crash recovery, bounded reacquisition")
}
testParkedFans()
testTransport()


private final class SimulatedConnection:CoolingSession {
    var answer: ((CoolingReply?) -> Void)?
    var responses: [CoolingReply]=[]
    var sent: [CoolingCommand]=[]
    var invalidated = false
    func authorize(_ completion: @escaping (CoolingReply?) -> Void) { answer=completion }
    func transmit(_ command: CoolingCommand, reply: @escaping (CoolingReply) -> Void) {
        sent.append(command)
        precondition(!responses.isEmpty)
        reply(responses.removeFirst())
    }
    func invalidate() { invalidated=true }
}
func testJourney() {
    let fixture = dualBoard(at:Date()).state
    guard CoolingCapability.eligible(fixture) else { return }
    let suite = "local.ari.LidStay.Tests."+UUID().uuidString
    let preferences = UserDefaults(suiteName:suite)!
    defer { preferences.removePersistentDomain(forName:suite) }
    for i in 0..<9 {
        let link = SimulatedConnection()
        let c = CoolingController(defaults:preferences, monitoring:false,interactive:i != 7, makeSession:{link})
        c.receive(fixture)
        check(c.canControl && c.canTest && !c.busy && !c.canReturn)
        switch i {
        case 0:
            c.testFans()
            check(c.busy && c.canReturn && !c.canControl)
            link.answer?(.cancelled)
            check(c.canControl && !c.canReturn && c.status == tr(CoolingReply.cancelled.key))
        case 1:
            c.fullSpeed()
            c.returnToSystem()
            link.answer?(nil)
            check(link.invalidated && link.sent.isEmpty && !c.busy)
        case 2:
            c.testFans()
            link.responses = [.probing,.testPassed]
            link.answer?(nil)
            check(c.busy && c.mode == .automatic && !link.invalidated)
            c.receive(fixture)
            check(!c.busy && !c.canReturn && link.invalidated && c.status == tr(CoolingReply.testPassed.key))
        case 3:
            link.responses = [.starting,.responding,.tracking,.automatic]
            c.fullSpeed()
            link.answer?(nil)
            check(c.busy && c.mode == .automatic)
            c.receive(fixture)
            check(c.mode == .full && c.canReturn && c.canControl)
            c.receive(fixture)
            check(c.mode == .full && c.status == tr(CoolingReply.tracking.key))
            var ok=false
            c.prepareToQuit { ok=$0 }
            check(link.invalidated && ok && !c.busy && c.mode == .automatic)
        case 4:
            link.responses = [.starting,.refused]
            c.applyPreset(2)
            link.answer?(nil)
            c.receive(fixture)
            check(link.invalidated && !c.busy && c.status == tr(CoolingReply.refused.key))
        case 5:
            link.responses = [.starting,.automatic]
            c.fullSpeed()
            link.answer?(nil)
            var invalid = fixture
            invalid.gpu=nil
            c.receive(invalid)
            check(link.invalidated && c.mode == .automatic && !c.canControl)
        case 6:
            link.responses = [.starting,.tracking,.tracking,.automatic]
            var f = c.preset(1)
            f.mode = .fixed
            c.apply(f)
            link.answer?(nil)
            c.receive(fixture)
            check(c.mode == .fixed)
            c.applyPreset(3)
            check(c.mode == .curve)
            c.returnToSystem()
            check(link.sent.count == 4 && link.invalidated && !c.canReturn)
        case 8:
            var events = [String]()
            c.onEvent = { event,_ in events.append(event) }
            link.responses = [.starting,.responding,.tracking,.responding,.tracking,.resuming,.tracking,.automatic]
            c.applyPreset(1)
            link.answer?(nil)
            check(c.busy && c.controlProgress == tr(CoolingReply.starting.key))
            for _ in 0..<4 { c.receive(fixture); check(c.mode == .curve && !c.busy) }
            check(events.count == 2)
            c.receive(fixture)
            check(c.mode == .curve && c.controlProgress == tr(CoolingReply.resuming.key))
            c.receive(fixture)
            check(c.mode == .curve && !c.busy && events.count == 4)
            c.returnToSystem()
            check(link.sent.allSatisfy { if case .check = $0 { return false }; return true })
        default:
            c.testFans()
            c.fullSpeed()
            check(link.answer == nil && link.sent.isEmpty && !c.busy)
        }
        c.shutdown()
    }
}
testJourney()
let script = AuthorizedCoolingSession.approvalScript(source:URL(fileURLWithPath:"/tmp/包含 ' 空格的路径/KWCooling"),uuid:UUID(),hostHash:String(repeating:"c", count:40))
try script.write(toFile:".build/fan-cache/approval.applescript",atomically:true,encoding:.utf8)


for side in 0...1 {
    let b=dualBoard(), journal=MemoryLease()
    b.delayedLane=side
    let trial=CoolingTrial(b,journal:journal)
    check(trial.step(.check,at:now) == .modeDenied)
    check(!b.delayedPending && b.state.free && !journal.pending)
}
print("Cooling: \(assertions) checks passed. Real local sockets, simulated hardware.")
