import Foundation
import CoreGraphics

let dual = PanelSnapshot(onlineBuiltIn: 42, onlineExternal: true, hasAwakeBuiltIn: true)
let clamshell = PanelSnapshot(onlineBuiltIn: nil, onlineExternal: true, hasAwakeBuiltIn: false)
let solo = PanelSnapshot(onlineBuiltIn: nil, onlineExternal: false, hasAwakeBuiltIn: false)
var calls = [Bool]()
let session = PanelSession { id, enable in
    precondition(id == 42)
    calls.append(enable)
    return true
}
func step(_ state: PanelSnapshot, _ closed: Bool, _ t: Double, _ requested: Bool = true) {
    _ = session.update(state, closed: closed, requested: requested, supported: true, now: t)
}
step(clamshell, true, 0)
step(clamshell, true, 2)
precondition(calls.isEmpty, "never guess a target")
step(dual, false, 3)
step(solo, true, 4)
step(solo, true, 6)
precondition(calls.isEmpty, "no external display")
step(clamshell, true, 7)
precondition(calls == [true], "first offline event must reconnect immediately")
step(clamshell, true, 7.01)
precondition(calls == [true], "reconnect the observed panel")
step(dual, true, 11)
step(dual, true, 13, false)
precondition(calls == [true, false], "restore only the formerly offline panel")
calls.removeAll()
step(dual, false, 14)
for t in 15...50 { step(clamshell, true, Double(t)) }
precondition((5...7).contains(calls.count), "back off rather than exhausting a fixed retry budget")
step(dual, false, 51)
step(dual, false, 52, false)
precondition(calls.allSatisfy { $0 }, "never disconnect an open laptop")
print("Panel transition tests passed")

var attemptTimes = [Double]()
var clock = 0.0
let transient = PanelSession { _, _ in
    attemptTimes.append(clock)
    return attemptTimes.count > 1
}
func sample(_ state: PanelSnapshot, closed: Bool, at time: Double) {
    clock = time
    _ = transient.update(state, closed: closed, requested: true, supported: true, now: time)
}
sample(dual, closed: false, at: 0)
sample(clamshell, closed: false, at: 0.01) // topology arrived before lid flag
sample(clamshell, closed: true, at: 0.02)
precondition(attemptTimes == [0.02])
sample(clamshell, closed: true, at: 0.03)
precondition(attemptTimes.count == 1, "notification burst must not hammer WindowServer")
let due = transient.nextCheckAt!
precondition(due < 0.25, "transient rejection should schedule a subsecond retry")
sample(clamshell, closed: true, at: due)
sample(dual, closed: true, at: due + 0.03)
precondition(attemptTimes == [0.02, due])
sample(dual, closed: true, at: 2)
precondition(transient.nextCheckAt == nil, "stable configuration should return to normal heartbeat")
print("Immediate reconnect and transient failure tests passed")

var reconnectCalls: [Bool] = []
var starts: [Int] = []
var readbacks: [Int] = []
var elapsed: [TimeInterval] = []
let repeated = PanelSession { id, enable in
    precondition(id == 42)
    reconnectCalls.append(enable)
    return true
}
repeated.onEvent = { event in
    switch event {
    case .attempted(let n, accepted: let accepted):
        precondition(accepted)
        starts.append(n)
    case .recovered(let n, duration: let t):
        readbacks.append(n)
        elapsed.append(t)
    case .released: break
    }
}
func observe(_ state: PanelSnapshot?, t: Double, closed: Bool? = true, requested: Bool = true,
             suspended: Bool = false, supported: Bool = true) {
    _ = repeated.update(state, closed: closed, requested: requested, supported: supported, now: t, suspended: suspended)
}
observe(dual, t: 0, closed: false)
for cycle in 1...8 {
    let t = Double(cycle * 3600)
    observe(clamshell, t: t)
    observe(clamshell, t: t + 0.01)
    precondition(starts.count == cycle && readbacks.count == cycle - 1)
    observe(dual, t: t + 0.12)
    precondition(readbacks.count == cycle)
}
precondition(starts == Array(repeating: 1, count: 8) && readbacks == starts)
precondition(elapsed.allSatisfy { abs($0 - 0.12) < 0.001 })
observe(clamshell, t: 29000, suspended: true)
precondition(starts.count == 8 && repeated.nextCheckAt == nil)
observe(dual, t: 29001, requested: false)
precondition(reconnectCalls == Array(repeating: true, count: 8) + [false], "release ownership survives readback")
observe(clamshell, t: 29002, requested: false)
observe(clamshell, t: 29003, closed: nil)
observe(nil, t: 29004)
observe(clamshell, t: 29005, supported: false)
observe(PanelSnapshot(onlineBuiltIn: 43, onlineExternal: true, hasAwakeBuiltIn: false), t: 29006)
precondition(reconnectCalls.count == 9 && repeated.nextCheckAt == nil)
print("Eight independent panel outages, suspension, mismatched identity and cancellation passed")

var deniedAt: [Double] = []
var deniedClock = 0.0
let denied = PanelSession { _, _ in deniedAt.append(deniedClock); return false }
_ = denied.update(dual, closed: false, requested: true, supported: true, now: deniedClock)
for tick in 0...12000 {
    deniedClock = Double(tick) / 10
    _ = denied.update(clamshell, closed: true, requested: true, supported: true, now: deniedClock)
}
precondition((20...30).contains(deniedAt.count), "must continue with bounded retries over twenty simulated minutes")
precondition(zip(deniedAt.dropFirst(8), deniedAt.dropFirst(7)).allSatisfy { $0 - $1 >= 59.9 })
precondition(deniedAt.last! > 1140)
let beforeCancel = deniedAt.count
for tick in 1201...1800 {
    _ = denied.update(clamshell, closed: true, requested: false, supported: true, now: Double(tick))
}
precondition(deniedAt.count == beforeCancel && denied.nextCheckAt == nil)
print("Long refusal backoff and switch-off cancellation passed")

do {
    var requests = [Bool]()
    let test = PanelSession { id, enable in
        precondition(id == 42)
        requests.append(enable)
        return true
    }
    func samplePanel(_ s: PanelSnapshot,closed:Bool,now:Double,suspended:Bool=false) {
        _ = test.update(s,closed:closed,requested:true,supported:true,now:now,suspended:suspended)
    }
    samplePanel(dual,closed:false,now:0)
    samplePanel(dual,closed:true,now:0.1)
    precondition(requests.isEmpty && test.nextCheckAt! < 0.121)
    samplePanel(dual,closed:true,now:0.12)
    samplePanel(clamshell,closed:true,now:0.13)
    precondition(requests == [true] && test.nextCheckAt! <= 0.151)
    for i in 0..<20 { samplePanel(clamshell,closed:true,now:0.16+Double(i)/100) }
    precondition(requests == [true],"readbacks do not spam WindowServer")
    samplePanel(dual,closed:true,now:0.54)
    test.release(dual,closed:true)
    precondition(requests == [true,false],"only release the observed removal")
    samplePanel(dual,closed:false,now:1.01)
    samplePanel(dual,closed:true,now:1.02)
    samplePanel(dual,closed:true,now:2.03)
    test.release(dual,closed:true)
    precondition(requests == [true,false],"never submit while reported healthy")
    print("PASS: no transaction on a healthy display, early readback and one immediate request on a real loss")
}
do {
    var approach = LidApproach()
    precondition(LidApproach.angle([1,90,0]) == 90 && LidApproach.angle([1,0,0]) == 0)
    precondition(LidApproach.angle([2,0,0]) == nil && LidApproach.angle([1,0,1]) == nil && LidApproach.angle([]) == nil)
    approach.observe(100,at:0)
    approach.observe(65,at:0.13)
    precondition(!approach.nearClosing(0.13) && approach.nextAngleInterval(0.13) <= 0.035)
    approach.observe(27,at:0.17)
    precondition(approach.nearClosing(0.18))
    approach.observe(35,at:0.20)
    precondition(!approach.nearClosing(0.21))
    approach.observe(99,at:0.3)
    approach.observe(5,at:0.4)
    precondition(approach.nearClosing(0.5) && !approach.nearClosing(1.1))
    print("PASS: hinge report validation, bounded approach tracking, reopening cancellation")
}

do {
    var holds = 0, releases = 0
    var active = false
    let protection = PanelProtection { _ in
        holds += 1
        return .init(active: {active}, invalidate: {releases += 1})
    }
    for tick in 0..<300 {
        protection.update(dual,open:true,requested:true,now:Double(tick)/10)
    }
    precondition(!protection.isHeld && holds == 1 && releases == 1)
    active = true
    protection.update(dual,open:true,requested:true,now:30)
    precondition(protection.isHeld)
    protection.update(nil,open:false,requested:true,now:31)
    precondition(protection.isHeld)
    protection.update(dual,open:true,requested:false,now:32)
    protection.reset()
    precondition(!protection.isHeld && releases == 2)
    print("PASS: inactive assertions released, retries throttled, hold survives transient missing topology, idempotent cancellation")
}

do {
    var requests = 0
    let state = PanelSession { _,on in precondition(on); requests += 1; return false }
    func observe(_ snapshot:PanelSnapshot,_ now:Double,closed:Bool=true) {
        _ = state.update(snapshot,closed:closed,requested:true,supported:true,now:now)
    }
    observe(dual,0,closed:false)
    observe(clamshell,1)
    observe(clamshell,2)
    observe(clamshell,4)
    observe(solo,4.01)
    observe(clamshell,4.02)
    precondition(requests == 4,"external reattachment should clear stale backoff")
    print("PASS: reattachment during declined configuration uses new external topology immediately")
}

