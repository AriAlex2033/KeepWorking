import Foundation

var failures = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    if condition() { print("PASS: \(name)") }
    else { print("FAIL: \(name)"); failures += 1 }
}

check(CommandText.sleepDisabled(in: "System-wide power settings:\n SleepDisabled\t0\n") == false, "parse disabled=0")
check(CommandText.sleepDisabled(in: " SleepDisabled\t1\n") == true, "parse disabled=1")
check(CommandText.sleepDisabled(in: " SleepDisabled\t2\n") == nil, "reject invalid value")
check(CommandText.sleepDisabled(in: "notSleepDisabled 1\n") == nil, "reject similar key")
check(CommandText.sleepDisabled(in: "SleepDisabled 1 extra\n") == nil, "reject ambiguous setting")

check(CommandText.sleepDisabled(in: "SleepDisabled 1\nSleepDisabled 0\n") == nil, "reject duplicate values")
check(CommandText.shellQuote("a'b $1") == "'a'\\''b $1'", "shell quoting")
check(CommandText.appleScriptString("\"\\\r\n") == "\"\\\"\\\\\\r\\n\"", "AppleScript quoting")

// Deterministic fake assertions only, including the previously live smoke test.
// This test does not launch osascript, authorize changes or touch IOKit hardware.
var nextID: UInt32 = 0
var ids = [UInt32: Bool]()
var wakes = 0
let assertions = AwakeAssertions(backend: .init(acquire: { display in
    nextID += 1
    ids[nextID] = display
    return nextID
}, valid: { ids[$0] != nil }, release: { ids[$0] = nil }, wake: { wakes += 1; return 0 }))
do {
    try assertions.setSystem(true)
    check(assertions.holdsSystem && !assertions.holdsDisplay, "system only")
    try assertions.setDisplay(true, wake: true)
    check(assertions.holdsSystem && assertions.holdsDisplay, "independent display assertion")
    try assertions.setSystem(false)
    check(!assertions.holdsSystem && assertions.holdsDisplay, "display only")
    try assertions.setDisplay(false)
    check(!assertions.holdsSystem && !assertions.holdsDisplay, "all released")
    try assertions.setDisplay(true)
    ids.removeAll()
    check(!assertions.holdsDisplay, "detect expired assertion")
    try assertions.setDisplay(true)
    check(assertions.holdsDisplay && !assertions.holdsSystem && wakes == 1, "recheck never declares user activity")
    assertions.release()
    assertions.release()
    check(ids.isEmpty, "idempotent cleanup")
} catch {
    assertions.release()
    print("FAIL: fake assertion test: \(error)")
    failures += 1
}
exit(failures == 0 ? 0 : 1)
