import Foundation
func read(_ list:[Int], _ cpu:Double?=nil,_ gpu:Double?=nil) -> MascotReading {
    MascotReading(speeds:list,cpu:cpu,gpu:gpu)
}
precondition(read([]).rpm == nil && read([]).revolutions == 0)
precondition(read([0,0]).rpm == 0 && read([0,0]).revolutions == 0)
precondition(read([0,2200]).rpm == 2200)
precondition(read([-1,22001]).rpm == nil)
precondition(read([], .nan, 88).temperature == 88 && read([],100,55).drops == 5)
precondition(read([],nil,nil).drops == 0 && read([],15,50).drops == 0)
precondition(read([1400],74,65).drops == 2)
precondition(read([],40,85).drops == 3)
var s = 0.0
for i in 1...20000 {
    let v = read([i]).revolutions
    precondition(v > s && v < 2.3)
    s = v
}
var p = RotorPhase()
p.change(to:0.25,at:300)
let prior = p.phase(at:303)
precondition(prior == 0.75)
p.change(to:1.1,at:303)
precondition(p.phase(at:303) == prior)
p.change(to:0,at:306)
precondition(p.phase(at:306) == p.phase(at:3600))
print("Mascot passed • stopped, missing, 20,000 RPM points, no jump, hottest sensor and 5 sweat levels")
precondition(SupplementalReadings.systemLoad(41960) == 41.96 && SupplementalReadings.systemLoad(-1) == nil)
precondition(SupplementalReadings.gpuPercent(101) == nil && SupplementalReadings.gpuPercent(12) == 12)
print("Supplemental telemetry input checks passed")
