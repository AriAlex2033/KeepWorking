import Foundation
let format = DateFormatter()
format.locale = Locale(identifier:"en_US_POSIX")
format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSXX"
func t(_ value:String)->Date { format.date(from:"2026-12-24 \(value)+0800")! }
let closed = t("16:03:44.999")
let c = "clamshell state:2 sent to IOMFB"
let o = "clamshell state:1 sent to IOMFB"
let down = "Display 1 set power state 0"
let up = "Display 1 set power state 1"
func observation(_ rows:[(Double,String)],panel:UInt32 = 1) -> PanelAudit.Interval? {
    let data = rows.map { item in
        let stamp = format.string(from:closed.addingTimeInterval(item.0))
        return "{\"timestamp\":\"\(stamp)\",\"eventMessage\":\"\(item.1)\"}"
    }.joined(separator:"\n")
    return PanelAudit.measure(Data(data.utf8),panel:panel,close:closed)
}
let normal = [(0.008,c),(0.031,down),(0.545,up),(2.1,o)]
precondition(observation(normal)?.duration.map{ abs($0-0.514)<0.001 } == true)
precondition(observation(normal,panel:2) == nil)
precondition(observation([(0,down),(0.06,up)]) == nil)
precondition(observation([(0,c),(0.01,down),(0.02,o),(0.03,up)])?.on == nil)
precondition(observation([(0,c),(0.01,down),(0.02,c),(0.03,up)])?.on == nil)
precondition(observation([(0,c),(0.8,down),(0.92,up)]) == nil)
precondition(observation([(0,c),(0.05,down),(3.2,up)])?.on == nil)
precondition(observation([(-0.7,c),(-0.6,down),(-0.1,up)]) == nil)
precondition(PanelAudit.measure(Data(repeating:43,count:262145),panel:1,close:closed) == nil)
precondition(observation([(-1,c),(-0.98,down),(-0.5,up),(-0.3,o)]+normal) == observation(normal))
print("PASS: measured 514 ms, ignores other panels and unrelated transitions, never counts reopening, missing and excessive data")
if CommandLine.arguments.contains("--recorded") {
    DispatchQueue.global(qos:.utility).async {
        var all = true
        for date in ["14:52:13.598","14:52:24.666","14:52:29.270","16:03:44.999"] {
            let close=t(date)
            let result = PanelAudit.read(panel:1,close:close)
            print(date,"panel power:",result?.duration.map { String(format:"%.0f ms",$0*1000) } ?? "unavailable")
            if result?.duration == nil { all = false }
        }
        exit(all ? 0 : 1)
    }
    dispatchMain()
}
