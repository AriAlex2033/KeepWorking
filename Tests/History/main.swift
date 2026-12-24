import Foundation

// Fixed UTC clock and synthetic entries only. No power, display or fan drivers.
Language.selected = 1
let epoch = Date(timeIntervalSince1970: 1_704_067_200)
func t(_ seconds: TimeInterval) -> Date { epoch.addingTimeInterval(seconds) }
func entry(_ seconds: TimeInterval, _ kind: String = "sample", _ title: String = "状态采样",
           issue: Bool = false, awake: Bool = true, lid: Bool? = true) -> ActivityEntry {
    ActivityEntry(date: t(seconds), kind: kind, title: title, issue: issue,
                  awake: awake, lidClosed: lid, panelOnline: true, panelActive: true,
                  screenAsleep: false, panelAwake: true, powerSourceKnown: true)
}
func summary(_ entries: [ActivityEntry], _ start: Double = 0, _ end: Double = 300) -> HistorySummary {
    HistorySummary(entries, start: t(start), end: t(end))
}
var checks = 0
func check(_ test: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    guard test() else { fatalError("History, line \(line): \(message)") }
    checks += 1
}

do {
    let empty = summary([])
    check(empty.awakeDuration == "—" && empty.lidDuration == "—", "unobserved durations")
    check(empty.highest == nil && empty.row(at: t(0)) == nil, "absent observations")
    let single = summary([entry(15)])
    check(single.report().contains("常驻时长   —"), "one point cannot prove duration")
    check(single.row(at: t(15)) != nil && single.row(at: t(16)) == nil, "no extrapolation")
    let unknown = summary([entry(0, awake: false, lid: nil), entry(30, awake: false, lid: nil)])
    check(unknown.awakeDuration == "00:00:00" && unknown.lidDuration == "—", "zero vs unknown")
    check(HistorySummary.duration(59.9) == "00:01:00", "round to next minute")
    check(HistorySummary.duration(-9) == "00:00:00", "clock rollback")
    check(HistorySummary.duration(360_061) == "100:01:01", "multiday session")
}

do {
    var previous = entry(-20)
    previous.cpu = 105
    var first = entry(10, "lid", "已开盖", lid: false)
    first.cpu = 48
    var second = entry(35, "recovered", "内屏已恢复活动", awake: false)
    second.cpu = 50
    second.gpu = 64.5
    var next = entry(60, "screen", "显示器已睡眠", issue: true, awake: false)
    next.cpu = 110
    let day = summary([next, previous, second, first], 0, 60)
    check(day.rows == [second, first], "half-open date range and descending order")
    check(day.awakeTime == 35 && day.lidTime == 35, "clip both midnight boundaries")
    check(day.highest == 64.5 && day.recoveries == 1 && day.failures == 0, "in-day metrics only")
    check(day.row(at: t(0)) == previous && day.row(at: t(9)) == previous, "carry across midnight")
    check(day.row(at: t(10)) == first && day.row(at: t(59)) == second, "point and final interval")
    check(day.row(at: t(60)) == nil && day.row(at: t(-1)) == nil, "outside day")
}

do {
    let samples = stride(from: 0, through: 8 * 3600, by: 30).map { entry(Double($0)) }
    let run = summary(samples, 0, 8 * 3600 + 1)
    check(run.awakeDuration == "08:00:00" && run.lidDuration == "08:00:00", "8h simulated session")
    check(run.row(at: t(6 * 3600 + 17))?.date == t(6 * 3600), "drag inside long session")
    check(run.filtered("事件").isEmpty && run.filtered("采样").count == 961, "samples not events")
    let interrupted = summary([entry(0), entry(75), entry(151), entry(170)])
    check(interrupted.awakeTime == 94, "gap threshold is inclusive")
    check(interrupted.gaps == [DateInterval(start: t(75), end: t(151))], "inferred gap")
    check(interrupted.row(at: t(100)) == nil, "do not draw readings through missing samples")
    check(interrupted.report().contains("00:01:15.000 – 2024-01-01 00:02:31.000"), "inferred range in report")
    var gap = entry(25, "gap", "采样中断，期间状态未知", issue: true)
    gap.gapStart = t(-10)
    let clipped = summary([entry(-10), gap, entry(55)])
    check(clipped.gaps == [DateInterval(start: t(0), end: t(25))], "clip gaps at day boundary")
    check(clipped.row(at: t(12)) == nil && clipped.lidTime == 30, "gap under threshold")
    gap.gapStart = t(5)
    let delayed = summary([entry(0), entry(10, "network"), gap, entry(55)])
    check(delayed.row(at: t(8)) == nil && delayed.awakeTime == 35, "late gap overrides overlapping spans")
    check(delayed.row(at: t(10))?.kind == "network", "retain point evidence in a logging gap")
    let sleep = summary([entry(0), entry(10,"sleep"), entry(30,"network"), entry(45,"wake"),
                         entry(55,"app","应用已退出"), entry(68,"app","应用已启动"), entry(80)])
    check(sleep.sleeps == 1 && sleep.awakeTime == 32, "suspend until wake or restart")
    check(sleep.row(at: t(31)) == nil && sleep.row(at: t(60)) == nil, "no monitoring while suspended")
}

do {
    let launched = entry(0,"app","应用已启动",awake:false)
    let enabled = entry(10,"power","常驻已开启")
    let stop = entry(60,"power","正在恢复原来的睡眠设置",awake:false)
    let quit = entry(90,"app","应用已退出",awake:false)
    let restarted = entry(200,"app","应用已启动",awake:false)
    let current = entry(210,"power","常驻已开启")
    check(HistorySummary.lastCompletedRun(in:[]) == nil, "no history")
    check(HistorySummary.lastCompletedRun(in:[launched,enabled]) == nil, "active run never counted")
    let fallback = HistorySummary.lastCompletedRun(in:[quit,launched,restarted])
    check(fallback?.0 == launched.date && fallback?.1 == quit.date, "app-only fallback")
    let previous = HistorySummary.lastCompletedRun(in:[current,stop,restarted,enabled,quit,launched])
    check(previous?.0 == enabled.date && previous?.1 == stop.date, "latest completed power session")
    var gap = entry(180,"gap","上次退出未确认",issue:true,awake:false)
    gap.gapStart = t(35)
    let crash = HistorySummary.lastCompletedRun(in:[launched, gap, restarted])
    check(crash?.0 == launched.date && crash?.1 == gap.date, "include unconfirmed exit")
}

do {
    var sleeping = entry(20)
    sleeping.screenAsleep = true
    var retry = entry(33,"retry","内屏重连请求未被接受",issue:true)
    retry.attempt = 2
    var recovery = entry(34,"recovered","内屏已恢复活动")
    recovery.attempt = 3
    recovery.duration = 1.125
    let rows = [entry(0), entry(15,"external","外接显示器已连接"), sleeping,
                entry(30,"panel","内屏已离线",issue:true), retry]
    let pending = summary(rows).report()
    check(pending.contains("最后一次显示异常后尚无正常读数"), "unresolved display")
    check(pending.contains("最近正常读数   2024-01-01 00:00:15.000"), "screen sleep is not normal")
    check(pending.contains("首次异常   2024-01-01 00:00:30.000   内屏已离线"), "first problem")
    let fixed = summary(rows + [recovery, entry(91,"lock","屏幕已锁定")])
    let report = fixed.report()
    check(fixed.failures == 1 && fixed.recoveries == 1, "retry not double counted as display failure")
    check(report.contains("×2") && report.contains("×3   1.125 s"), "attempts and duration")
    check(report.contains("显示恢复后的首次正常读数") && !report.contains("尚无正常读数"), "restored")
    let hints = report.components(separatedBy: "可能相关的变化").last?.components(separatedBy:"无法判断").first ?? ""
    check(hints.contains("外接显示器已连接") && !hints.contains("屏幕已锁定"), "one-minute correlation window")
    check(report.contains("背光未验证") && report.contains("不能单独证明原因"), "diagnostic caveats")
    let issue = summary([entry(10,"protection","热压力变化",issue:true)]).report()
    check(issue.contains("首次异常   2024-01-01 00:00:10.000   热压力变化"), "power protection issue")
}

do {
    var row = entry(0, "fan", "=1+1", issue: true)
    row.detail = "  @test, \"quoted\"\nline"
    row.rpm = [1700, 1900]
    row.targets = [2100, 2250]
    row.wifiRSSI = -65
    row.powerSourceKnown = false
    row.battery = 73
    let others = ["sample","network","lid","sleep","wake","display","external","panel","screen","retry","recovered",
                  "lock","power","protection","error"].enumerated().map { entry(Double($0.offset + 1),$0.element) }
    let day = summary([row] + others)
    for (name, n) in ["全部记录":16, "事件":15, "异常":1, "风扇":1, "网络":1, "合盖":1, "睡眠":2, "电源":3, "显示":7, "采样":1] {
        check(day.filtered(name).count == n, "filter \(name)")
    }
    let csv = HistorySummary.csv(day.filtered("风扇"))
    check(csv.hasPrefix("\u{feff}utc,kind,") && csv.hasSuffix("\r\n"), "CSV with BOM and CRLF")
    check(csv.contains("\"'\u{3d}1+1\"") && csv.contains("\"'  @test, \"\"quoted\"\"\nline\""), "formula and quote escaping")
    check(csv.contains("\"-65\"") && csv.contains("\"1700 1900\",\"2100 2250\""), "negative RSSI and fan readings")
    check(csv.contains("\"\",\"73\"") && !csv.contains("\"network\""), "unknown power source and filtering")
}

do {
    // Load the same resource table as the app, from this test's isolated bundle.
    let base = Bundle.main.bundleURL
    let resource = base.appendingPathComponent("History.tsv")
    let translations = try String(contentsOf: resource, encoding: .utf8).split(separator: "\n")
    var keys = Set<String>()
    for line in translations {
        let fields = line.components(separatedBy: "|")
        check(fields.count == 8 && fields.allSatisfy { !$0.isEmpty }, "complete translation")
        check(keys.insert(fields[0]).inserted, "duplicate key within history table")
        check(Language.dictionary[fields[0]]?.count == 9, "nine locales including Traditional Chinese")
    }
    for url in try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
        if url.pathExtension == "tsv" && url.lastPathComponent != "History.tsv" {
            let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            check(keys.isDisjoint(with: lines.map { $0.components(separatedBy:"|")[0] }), "duplicate \(url.lastPathComponent)")
        } else if url.pathExtension == "json" {
            let dict = try JSONDecoder().decode([String:[String]].self, from: Data(contentsOf:url))
            check(keys.isDisjoint(with: dict.keys), "duplicate \(url.lastPathComponent)")
        }
    }
    let literals = try NSRegularExpression(pattern: #""([^"\n]*[一-龥][^"\n]*)""#)
    for file in ["HistoryPage","HistorySummary"] {
        let source = try String(contentsOfFile: "Sources/\(file).swift", encoding: .utf8) as NSString
        for match in literals.matches(in: source as String, range: NSRange(location: 0,length: source.length)) {
            let key = source.substring(with: match.range(at: 1))
            check(Language.dictionary[key] != nil, "missing translation \(key)")
        }
    }
    Language.selected = 3
    let sample = entry(10)
    check(summary([sample]).report().contains("Session report"), "localized report")
    check(HistorySummary.csv([sample]).contains("Status sample"), "localized CSV")
    check(Language.value("运行报告", 2) == "運行報告", "Traditional Chinese conversion")
}
do {
    func outcome(_ ordered: [ActivityEntry]) -> LidObservation.Outcome? {
        LidObservation.latest(Array(ordered.reversed()))?.outcome
    }
    check(outcome([entry(1)]) == nil,"no observed closure")
    let closed = entry(1,"lid","已合盖")
    let opened = entry(3,"lid","已开盖",lid:false)
    let offline = entry(1.12,"panel","内屏已离线",issue:true)
    let request = entry(1.13,"panel","已在合盖时请求保持内屏")
    var powerEvent = entry(1.03,"panel","内屏供电中断",issue:true)
    powerEvent.auditedClosure = closed.id
    powerEvent.duration = 0.514
    check(outcome([closed,powerEvent,request,opened]) == .powerCut(0.514),"power loss hidden by synchronous commit")
    let sleeping = LidObservation.latest([opened,entry(1.8,"sleep"),request,powerEvent,closed])
    check(sleeping?.sleep == .slept && sleeping?.outcome == .powerCut(0.514),"system sleep and panel power are independent")
    let continuous = LidObservation.latest([opened,request,powerEvent,closed])
    check(continuous?.sleep == .noneLogged && continuous?.lengthText == "2.00 s","no sleep event between observed edges")
    check(continuous?.focusID == powerEvent.id && continuous?.focusDate == powerEvent.date, "jump to power event")
    check(LidObservation.latest([request,closed])?.sleep == .pending,"active episode has no verdict")
    check(LidObservation.latest([opened,entry(2.8,"gap"),powerEvent,closed])?.sleep == .incomplete,"gap cannot be a sleep-free claim")
    check(LidObservation.latest([opened,entry(2.4,"app"),closed])?.sleep == .incomplete,"restart cannot be a sleep-free claim")
    check(LidObservation.latest([opened,entry(1.7,"wake"),closed])?.sleep == .slept,"wake cannot be a sleep-free claim")
    check(LidObservation.latest([entry(8,"lid","已开盖",lid:false),entry(6,"lid","已开盖",lid:false),closed])?.lengthText == "5.00 s","use first opening")
    check(LidObservation.latest([entry(100,"lid","已开盖",lid:false),closed])?.lengthText == "00:01:39","long lid duration")
    check(LidObservation.latest([entry(0.9,"lid","已开盖",lid:false),closed])?.sleep == .incomplete,"negative time is not shown")
    var duplicate = powerEvent
    duplicate.issue = false
    check(summary([closed,duplicate,offline,opened]).filtered("异常").count == 2 &&
          summary([closed,duplicate,offline,opened]).failures == 1, "include power evidence and count the outage once")
    check(outcome([closed,powerEvent,opened,entry(4,"lid","已合盖")]) == .underObservation,"do not reuse prior power cut")
    let beforeAudit = summary([closed,request,opened])
    let afterAudit = summary([closed,powerEvent,request,opened])
    check(afterAudit.spans.count == beforeAudit.spans.count && afterAudit.failures == 1,"power event is not a new system sample")
    check(outcome([closed,request,opened]) == .underObservation,"request alone does not prove recovery")
    check(outcome([closed,offline,request,opened]) == .interrupted,"opening does not count as recovery")
    check(outcome([closed,entry(1.5,"gap"),opened]) == .unknown,"lost observation while closed")
    check(outcome([closed,entry(1.5,"sleep"),opened]) == .slept,"reported sleep")
    check(outcome([closed,opened,entry(4,"sleep")]) == .underObservation,"later sleep belongs to another session")
    for ms in [444,544,611] {
        let online = entry(1.12+Double(ms)/1000,"panel","内屏已上线")
        let value = outcome([closed,offline,request,online,opened])
        guard case let .reconnected(length) = value else { fatalError("expected observed recovery") }
        check(LidObservation.interval(length) == "\(ms) ms","millisecond precision")
    }
    var observed = closed
    observed.panelOnline = false
    observed.panelAwake = false
    let before = entry(0.9,"panel","内屏已离线",issue:true,lid:false)
    let after = entry(1.041,"panel","内屏已活动")
    guard case let .reconnected(length) = outcome([before,observed,after,opened]) else { fatalError() }
    check(LidObservation.interval(length) == "141 ms","loss immediately before lid edge")
    check(outcome([closed,offline,opened,entry(4,"lid","已合盖")]) == .underObservation,"latest session only")
    check(outcome([observed,entry(1.1,"lid","已开盖",lid:false)]) == .interrupted,"loss seen on the lid sample")
    check(LidObservation.interval(-1) == "—" && LidObservation.interval(.nan) == "—","invalid durations")
}
do {
    Language.selected = 1
    var close = entry(0,"lid","已合盖")
    close.externalCount = 1
    close.displayRequested = false
    let loss = entry(0.2,"panel","内屏已离线")
    let open = entry(2.29,"lid","已开盖",lid:false)
    var later = entry(3,"display","请求保持屏幕常亮",lid:false)
    later.displayRequested = true
    later.externalCount = 0
    let observation = LidObservation.latest([later,open,loss,close])
    check(observation?.displayRequested == false && observation?.outcome == .interrupted, "old toggle belongs to its own closure")
    check(observation?.context == "外屏 1 · 永不休眠 已开启 · 屏幕常亮 已关闭", "remember topology, both switches")
    check(summary([close,loss,open,later]).report().contains(observation!.context!), "report carries historical status")
    check(open.lidContext == nil && later.lidContext == nil,"no closure metadata on unrelated rows")
    close.displayRequested = true
    for name in ["经典 1.0.2","提前检测"] {
        close.detail = name
        let tagged = LidObservation.latest([later,open,loss,close])
        check(tagged?.context?.hasSuffix(" · " + name) == true, "retain the detection method of that particular closure")
        check(summary([close,loss,open,later]).report().contains(name), "report includes detection mode")
    }
    close.detail = ""
    close.externalCount = 0
    check(close.lidContext == "外屏 0 · 永不休眠 已开启 · 屏幕常亮 已开启","solo state")
    close.externalCount = nil
    close.displayRequested = nil
    check(close.lidContext == "永不休眠 已开启", "no guessed state on older rows")
}
print("History: \(checks) checks passed (synthetic data only)")
