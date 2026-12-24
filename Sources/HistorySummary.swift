import Foundation

extension ActivityEntry {
    /// Use the snapshot recorded at the lid edge. Current switches can have
    /// changed by the time a user looks back at a brief panel outage.
    var lidContext: String? {
        guard kind == "lid", lidClosed == true else { return nil }
        var parts = [String]()
        if let n = externalCount, n >= 0 { parts.append(tr("外屏") + " " + String(n)) }
        else if let external { parts.append(tr(external ? "外接显示器已连接" : "外接显示器已断开")) }
        parts.append(tr("永不休眠") + " " + tr(awake ? "已开启" : "已关闭"))
        if let requested = displayRequested {
            parts.append(tr("屏幕常亮") + " " + tr(requested ? "已开启" : "已关闭"))
        }
        return parts.joined(separator:" · ")
    }
}

/// A recorded point is an observation. Only join two observations when the
/// second confirms current monitoring, without filling an intervening gap,
/// sleep, app exit or restart. The first point beyond a date boundary is
/// included solely for clipping intervals, not for the day's event counts.
struct HistorySummary {
    struct Span {
        let start: Date
        let end: Date
        let state: ActivityEntry
        var length: TimeInterval { end.timeIntervalSince(start) }
    }
    let start: Date
    let end: Date
    let rows: [ActivityEntry]
    let spans: [Span]
    let gaps: [DateInterval]
    let awakeTime: TimeInterval
    let lidTime: TimeInterval
    var awakeDuration: String { spans.isEmpty ? "—" : Self.duration(awakeTime) }
    var lidDuration: String { spans.contains { $0.state.lidClosed != nil } ? Self.duration(lidTime) : "—" }
    let highest: Double?
    let failures: Int
    let sleeps: Int
    let recoveries: Int

    init(_ input: [ActivityEntry], start: Date, end: Date) {
        self.start = start
        self.end = end
        let ordered = input.sorted { $0.date < $1.date }
        let contained = ordered.filter { $0.date >= start && $0.date < end }
        rows = Array(contained.reversed())
        highest = contained.flatMap { [$0.cpu, $0.gpu].compactMap { $0 } }.filter(\.isFinite).max()
        failures = contained.filter { $0.issue && ["panel", "screen"].contains($0.kind) }.count
        sleeps = contained.filter { $0.kind == "sleep" }.count
        recoveries = contained.filter { $0.kind == "recovered" }.count
        var valid: [Span] = []
        // A crash can leave no explicit gap event. Keep inferred gaps out of
        // the event count, but include their bounds in the diagnostic report.
        var missing: [DateInterval] = []
        func markMissing(_ from: Date, _ to: Date) {
            var left = max(start, from)
            let right = min(end, to)
            guard left < right else { return }
            // A wake notification can arrive just before a gap marker whose
            // start predates that notification. Never count overlapping time.
            while let last = missing.last, last.end >= left {
                left = min(left, last.start)
                missing.removeLast()
            }
            while let prior = valid.last, prior.end > left {
                valid.removeLast()
                if prior.start < left {
                    valid.append(Span(start: prior.start, end: left, state: prior.state))
                }
            }
            missing.append(DateInterval(start: left, end: right))
        }
        if let first = ordered.first, let from = first.gapStart { markMissing(from, first.date) }
        var suspended = false
        // Post-hoc power events describe a single instant, not a complete
        // sample to propagate into the following time span.
        let states = ordered.filter { $0.auditedClosure == nil }
        for (a,b) in zip(states, states.dropFirst()) {
            if a.kind == "sleep" || (a.kind == "app" && a.title == "应用已退出") { suspended = true }
            if a.kind == "wake" || (a.kind == "app" && a.title == "应用已启动") { suspended = false }
            let left = max(start, a.date)
            let right = min(end, b.date)
            if let from = b.gapStart {
                markMissing(from, b.date)
                continue
            }
            guard right > left, !suspended, b.kind != "wake",
                  !(b.kind == "app" && b.title == "应用已启动") else { continue }
            if b.kind == "gap" || b.date.timeIntervalSince(a.date) > ActivityLog.gapInterval {
                markMissing(left, right)
                continue
            }
            valid.append(Span(start: left, end: right, state: a))
        }
        gaps = missing
        spans = valid
        awakeTime = valid.reduce(0) { $0 + ($1.state.awake ? $1.length : 0) }
        lidTime = valid.reduce(0) { $0 + ($1.state.lidClosed == true ? $1.length : 0) }
    }

    static func lastCompletedRun(in entries: [ActivityEntry]) -> (Date, Date)? {
        var opened: Date?
        var last: (Date, Date)?
        var appStarted: Date?
        var appLast: (Date, Date)?
        var prior: Date?
        for item in entries.sorted(by: { $0.date < $1.date }) {
            if item.kind == "app" && item.title == "应用已启动" {
                if let first = appStarted, let previous = prior { appLast = (first, previous) }
                appStarted = item.date
            } else if item.kind == "app" && item.title == "应用已退出", let first = appStarted {
                appLast = (first, item.date)
                appStarted = nil
            }
            if item.kind == "power" && item.title == "常驻已开启" { opened = item.date }
            if let first = opened, !item.awake {
                last = (first, item.date)
                opened = nil
            }
            prior = item.date
        }
        return last ?? appLast
    }

    func row(at time: Date) -> ActivityEntry? {
        var lower = 0, upper = rows.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if rows[mid].date > time { lower = mid + 1 } else { upper = mid }
        }
        if lower < rows.count, rows[lower].date == time { return rows[lower] }
        lower = 0
        upper = spans.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if spans[mid].end <= time { lower = mid + 1 } else { upper = mid }
        }
        guard lower < spans.count, spans[lower].start <= time else { return nil }
        return spans[lower].state
    }

    func filtered(_ key: String) -> [ActivityEntry] {
        switch key {
        case "事件": return rows.filter { $0.kind != "sample" }
        case "异常": return rows.filter { $0.issue || $0.auditedClosure != nil }
        case "合盖": return rows.filter { $0.kind == "lid" }
        case "显示": return rows.filter { ["panel","screen","display","external","retry","recovered","lock"].contains($0.kind) }
        case "睡眠": return rows.filter { ["sleep","wake"].contains($0.kind) }
        case "电源": return rows.filter { ["power","protection","error"].contains($0.kind) }
        case "网络": return rows.filter { $0.kind == "network" }
        case "风扇": return rows.filter { $0.kind == "fan" }
        case "采样": return rows.filter { $0.kind == "sample" }
        default: return rows
        }
    }

    static func csv(_ entries: [ActivityEntry]) -> String {
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func cell(_ s: String) -> String {
            let prefix = s.drop(while: { $0.isWhitespace }).first
            let formula = prefix.map { "=+@-".contains($0) } == true && Double(s) == nil
            let safe = formula || s.first?.isNewline == true || s.first == "\t" ? "'" + s : s
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        func number<T>(_ value: T?) -> String { value.map { String(describing: $0) } ?? "" }
        func fans(_ values: [Int]) -> String { values.map(String.init).joined(separator: " ") }
        var result = "\u{feff}utc,kind,title,detail,issue,awake,displayRequested,displayActive,lidClosed,panelOnline,panelActive,panelAwake,externalCount,screenAsleep,locked,sleepDisabled,onBattery,batteryPercent,network,wifiRSSI,cpuC,gpuC,rpm,targets,thermal,attempt,durationSeconds,unknownSinceUTC\r\n"
        for e in entries {
            let cells: [String] = [
                timestamp.string(from: e.date), e.kind, tr(e.title), tr(e.detail), number(e.issue), number(e.awake),
                number(e.displayRequested), number(e.display), number(e.lidClosed), number(e.panelOnline),
                number(e.panelActive), number(e.panelAwake), number(e.externalCount), number(e.screenAsleep),
                number(e.locked), number(e.sleepDisabled), e.powerSourceKnown == false ? "" : number(e.onBattery),
                number(e.battery), tr(e.network), number(e.wifiRSSI), number(e.cpu), number(e.gpu),
                fans(e.rpm), fans(e.targets), number(e.thermal), number(e.attempt), number(e.duration),
                e.gapStart.map { timestamp.string(from: $0) } ?? ""
            ]
            result += cells.map(cell).joined(separator: ",") + "\r\n"
        }
        return result
    }

    static func duration(_ time: TimeInterval) -> String {
        let t = max(0, Int(time.rounded()))
        return String(format: "%02d:%02d:%02d", t/3600, t/60 % 60, t%60)
    }

    func report() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        func date(_ value: Date) -> String { formatter.string(from: value) }
        func observation(_ e: ActivityEntry) -> String {
            var text = date(e.date) + "   " + tr(e.title)
            if let start = e.gapStart { text = date(start) + " – " + text }
            if !e.detail.isEmpty { text += "   " + tr(e.detail) }
            if let context = e.lidContext { text += "   " + context }
            if let n = e.attempt { text += "   ×\(n)" }
            if let elapsed = e.duration { text += String(format:"   %.3f s",elapsed) }
            return text
        }
        let ordered = Array(rows.reversed())
        let problem = ordered.first { $0.issue }
        func normalDisplay(_ e: ActivityEntry) -> Bool {
            e.panelOnline == true && e.panelAwake == true && e.panelActive != false &&
                e.screenAsleep != true && !e.issue && !["sleep","wake","gap","app","retry"].contains(e.kind)
        }
        let good = ordered.last { e in
            normalDisplay(e) && e.date < (problem?.date ?? end)
        }
        let lastPanelIssue = ordered.last { $0.issue && ["screen","panel","retry"].contains($0.kind) }
        let restored = lastPanelIssue.flatMap { issue in
            ordered.first { $0.date > issue.date && normalDisplay($0) }
        }
        let peak = highest.map { String(format: "%.1f °C", $0) } ?? "—"
        var lines = [
            tr("运行报告"), "\(date(start)) – \(date(min(end, Date())))   \(TimeZone.current.identifier)", "",
            tr("已观测事实"),
            tr("常驻时长") + "   " + awakeDuration,
            tr("合盖时长") + "   " + lidDuration,
            tr("显示异常") + "   \(failures)     " + tr("系统睡眠") + "   \(sleeps)     " +
                tr("恢复次数") + "   \(recoveries)     " + tr("最高温度") + "   " + peak,
            tr("最近正常读数") + "   " + (good.map { date($0.date) } ?? "—"),
            tr("首次异常") + "   " + (problem.map(observation) ?? "—")
        ]
        if let restored {
            lines.append(tr("显示恢复后的首次正常读数") + "   " + date(restored.date))
        } else if lastPanelIssue != nil {
            lines.append(tr("最后一次显示异常后尚无正常读数"))
        }
        let hints = ordered.filter { ["external","sleep","lock","protection","power"].contains($0.kind) }
            .filter { item in problem.map { abs($0.date.timeIntervalSince(item.date)) <= 60 } ?? false }
        lines += ["", tr("可能相关的变化"), tr("异常前后一分钟的记录不能单独证明原因")]
        lines += hints.isEmpty ? ["—"] : hints.map(observation)
        lines += ["",tr("无法判断"),tr("背光未验证，采样空白时段状态未知"),tr("时长仅累计连续观测区间")]
        lines += gaps.map { date($0.start) + " – " + date($0.end) + "   " + tr("采样中断，期间状态未知") }
        lines += ["",tr("事件")]
        lines += ordered.filter { $0.kind != "sample" }.map(observation)
        return lines.joined(separator: "\n")
    }
}

/// Most recent monitored closure. Uses the observed offline/online timestamps;
/// never infer panel continuity from a successful request or a later reopening.
struct LidObservation {
    enum Outcome: Equatable {
        case underObservation, reconnected(TimeInterval), powerCut(TimeInterval?), interrupted, slept, unknown
    }
    let date: Date
    let context: String?
    let displayRequested: Bool?
    let outcome: Outcome
    enum SleepEvidence: Equatable { case slept, noneLogged, pending, incomplete }
    let sleep: SleepEvidence
    let closedDuration: TimeInterval?
    let focusID: UUID
    let focusDate: Date
    var lengthText: String? {
        guard let value = closedDuration, value.isFinite, value >= 0 else { return nil }
        return value < 60 ? Self.interval(value) : HistorySummary.duration(value)
    }

    static func interval(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        return seconds < 1 ? String(format:"%.0f ms",seconds * 1000) : String(format:"%.2f s",seconds)
    }

    static func latest(_ recent: [ActivityEntry]) -> LidObservation? {
        guard let close = recent.first(where: { $0.kind == "lid" && $0.lidClosed == true }) else { return nil }
        // A CoreGraphics topology update may arrive just before the lid flag.
        // Carry only a known loss into this episode and never use a reopening
        // to claim a successful recovery while the lid was still shut.
        let previous = recent.first { $0.date < close.date && ["lid","panel","gap","app","sleep"].contains($0.kind) }
        var missing: Date?
        if close.panelOnline == false || close.panelAwake == false {
            if let previous, previous.kind == "panel",
               ["内屏已离线","内屏停止活动"].contains(previous.title),
               close.date.timeIntervalSince(previous.date) < 1 {
                missing = previous.date
            } else { missing = close.date }
        }
        var restored: TimeInterval?
        var observed = false
        let cut = recent.first { $0.auditedClosure == close.id }
        guard let index = recent.firstIndex(where: { $0.id == close.id }) else { return nil }
        let episode = recent[...index].reversed().prefix { !($0.kind == "lid" && $0.lidClosed == false) }
        let open = recent[..<index].last { $0.kind == "lid" && $0.lidClosed == false }
        let completed = open.flatMap { item -> TimeInterval? in
            let length = item.date.timeIntervalSince(close.date)
            return length.isFinite && length >= 0 ? length : nil
        }
        let interrupted = episode.contains { $0.kind == "gap" || $0.kind == "app" ||
            ($0.kind == "lid" && $0.lidClosed == nil) } || (open != nil && completed == nil)
        let slept = episode.first { $0.kind == "sleep" || $0.kind == "wake" }
        let evidence: SleepEvidence = slept != nil ? .slept :
            (interrupted ? .incomplete : completed == nil ? .pending : .noneLogged)
        let focus = cut ?? slept ?? close
        func observation(_ outcome:Outcome) -> Self {
            // Keep the historical labels of earlier builds when reading saved events.
            let strategy = ["经典 1.0.2", "提前检测"].contains(close.detail) ? tr(close.detail) : nil
            let context = [close.lidContext,strategy].compactMap { $0 }.joined(separator:" · ")
            return Self(date:close.date, context:context.isEmpty ? nil : context, displayRequested:close.displayRequested,
                 outcome:outcome, sleep:evidence, closedDuration:interrupted ? nil:completed,
                 focusID:focus.id, focusDate:focus.date)
        }
        for event in episode {
            if event.auditedClosure != nil { continue }
            guard event.lidClosed == true else { continue }
            if event.kind == "panel" && ["内屏已离线","内屏停止活动"].contains(event.title) {
                missing = missing ?? event.date
            } else if event.panelAwake == true && (event.kind == "recovered" ||
                        (event.kind == "panel" && ["内屏已上线","内屏已活动"].contains(event.title))) {
                if let start = missing { restored = max(0,event.date.timeIntervalSince(start)) }
                else if restored == nil, event.kind == "recovered", let duration = event.duration,
                        duration.isFinite, duration >= 0 { restored = duration }
                missing = nil
            }
            if event.panelAwake == true { observed = true }
        }
        if let cut { return observation(.powerCut(cut.duration)) }
        if slept != nil { return observation(.slept) }
        if interrupted { return observation(.unknown) }
        if missing != nil { return observation(.interrupted) }
        if let restored { return observation(.reconnected(restored)) }
        return observation(observed ? .underObservation:.unknown)
    }
}
