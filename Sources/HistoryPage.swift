import Combine
import SwiftUI
import UniformTypeIdentifiers

struct HistoryPage: View {
    @EnvironmentObject var log: ActivityLog
    @EnvironmentObject var workspace: Workspace
    @Environment(\.interfaceMotion) private var motion
    @State private var day = Date()
    @State private var filter = "事件"
    @State private var summary: HistorySummary?
    @State private var selected: Date?
    @State private var pendingFocus: UUID?
    @State private var focus: UUID?
    @State private var preview = ""
    @State private var showingReport = false
    @State private var notice = ""
    @State private var loadingReport = false
    @State private var request = UUID()
    private let timer = Timer.publish(every: ActivityLog.sampleInterval, on: .main, in: .common).autoconnect()
    private let filters = ["事件","异常","合盖","显示","睡眠","电源","网络","风扇","采样","全部记录"]
    private var calendar: Calendar { .current }
    private var lowerLimit: Date {
        calendar.startOfDay(for: Date().addingTimeInterval(-Double(ActivityLog.retentionDays) * 86400))
    }

    var body: some View {
        ScrollViewReader { proxy in
            records
                .onChange(of: focus) { id in
                    guard let id else { return }
                    DispatchQueue.main.async { proxy.scrollTo(id,anchor:.center); focus = nil }
                }
        }
    }

    private var records: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                controls
                if log.writeFailed {
                    Label(tr("本地记录读写失败，部分时段可能缺失"),systemImage:"exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                }
                if let stats = summary {
                    metrics(stats)
                    if !stats.rows.isEmpty {
                        HistoryTimeline(summary: stats, selected: $selected)
                    }
                    events(stats)
                } else { ProgressView().frame(maxWidth:.infinity).padding(32) }
                Label(tr("记录仅保存在本机，保留 90 天"),systemImage:"internaldrive")
                    .font(.caption).foregroundColor(.secondary)
            }.padding(.horizontal,2).padding(.bottom,25)
        }
        .onAppear { followTarget() }
        .onChange(of:workspace.historyTarget?.id) { id in if id != nil { followTarget() } }
        .onDisappear { request = UUID() }
        .onChange(of: day) { _ in selected = nil; summary = nil; reload() }
        .onChange(of: log.recent.map(\.id)) { _ in if calendar.isDateInToday(day) { reload() } }
        .onReceive(timer) { _ in if calendar.isDateInToday(day) { reload() } }
        .sheet(isPresented:$showingReport) { reportSheet }
        .alert(tr("运行记录"), isPresented:Binding(get: { !notice.isEmpty },set: { if !$0 { notice = "" } })) {
            Button(tr("好")) { notice = "" }
        } message: { Text(notice) }
    }

    private var controls: some View {
        HStack(spacing:9) {
            Button { shift(-1) } label: { Image(systemName:"chevron.left") }
                .disabled(calendar.isDate(day,inSameDayAs:lowerLimit)).help(tr("前一天"))
            DatePicker(tr("日期"),selection:$day, in:lowerLimit...Date(),displayedComponents:.date)
                .labelsHidden().datePickerStyle(.field).fixedSize()
            Button { shift(1) } label: { Image(systemName:"chevron.right") }
                .disabled(calendar.isDateInToday(day)).help(tr("后一天"))
            Button(tr("今天")) { day = Date() }
            Spacer(minLength:3)
            if loadingReport { ProgressView().controlSize(.small) }
            Menu {
                Button(tr("当日诊断报告")) {
                    if let summary { present(summary) }
                }.disabled(summary?.rows.isEmpty != false)
                Button(tr("上一次运行报告")) { previousReport() }
            } label: {
                Label(tr("运行报告"), systemImage:"doc.text.magnifyingglass")
            }.fixedSize().disabled(loadingReport)
            Button {
                if let summary {
                    let rows = summary.filtered(filter)
                    save(.commaSeparatedText, name:"Keep-Working.csv") { HistorySummary.csv(rows) }
                }
            } label: { Label(tr("导出 CSV"),systemImage:"square.and.arrow.up") }
                .disabled(summary?.filtered(filter).isEmpty != false)
        }.padding(.vertical,3)
    }

    private func metric(_ title: String, _ value: String, highlight: Bool = false) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(tr(title)).font(.system(size:12,weight:.medium)).foregroundColor(.secondary)
                .lineLimit(2).minimumScaleFactor(0.75)
            Text(value).font(.system(size:20,weight:.semibold)).monospacedDigit()
                .foregroundColor(highlight ? .orange : .primary).lineLimit(1).minimumScaleFactor(0.64)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func metrics(_ stats: HistorySummary) -> some View {
        let hasRows = !stats.rows.isEmpty
        return VStack(alignment:.leading,spacing:12) {
            HStack(alignment:.bottom,spacing:10) {
                metric("常驻时长",stats.awakeDuration)
                metric("合盖时长",stats.lidDuration)
                metric("显示异常",hasRows ? String(stats.failures) : "—",highlight:stats.failures>0)
                metric("系统睡眠",hasRows ? String(stats.sleeps) : "—")
                metric("恢复次数",hasRows ? String(stats.recoveries) : "—")
                metric("最高温度",stats.highest.map { String(format:"%.1f °C",$0) } ?? "—")
            }
            Text(tr("时长仅累计连续观测区间")).font(.caption).foregroundColor(.secondary)
        }.padding(18).surface()
    }

    private func events(_ stats: HistorySummary) -> some View {
        let entries = stats.filtered(filter)
        return LazyVStack(alignment:.leading,spacing:0) {
            HStack {
                Text(tr("时间轴")).font(.headline)
                Text(String(entries.count)).monospacedDigit().foregroundColor(.secondary)
                Spacer()
                Picker(tr("筛选"), selection:$filter) {
                    ForEach(filters,id:\.self) { Text(tr($0)).tag($0) }
                }.labelsHidden().fixedSize()
            }.padding(.bottom,10)
            if entries.isEmpty {
                Text(tr("此范围内没有记录")).foregroundColor(.secondary)
                    .frame(maxWidth:.infinity).padding(.vertical,25)
            }
            ForEach(entries) { row in
                Divider()
                Button { selected = row.date } label: {
                    VStack(alignment:.leading,spacing:1) {
                        ActivityRow(item:row,full:true)
                        if let since = row.gapStart {
                            Text(since.formatted(date:.numeric,time:.standard)+" → "+row.date.formatted(date:.numeric,time:.standard))
                                .font(.caption).foregroundColor(.secondary).padding(.bottom,7)
                        }
                    }.padding(.horizontal,6).contentShape(Rectangle())
                        .background(selected == row.date ? Color.teal.opacity(0.10) : .clear,in:RoundedRectangle(cornerRadius:10))
                        .animation(motion ? InteractionMotion.tint:nil,value:selected == row.date)
                }.buttonStyle(PressFeedback(scale:0.992)).id(row.id)
            }
        }.padding(18).surface()
    }

    private var reportSheet: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(tr("运行报告")).font(.title2.bold())
            ScrollView {
                Text(preview).textSelection(.enabled).font(.system(size:12,design:.monospaced))
                    .frame(maxWidth:.infinity,alignment:.leading).padding()
            }.surface(12)
            HStack {
                Button(tr("关闭")) { showingReport = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(tr("导出报告")) {
                    let copy = preview
                    showingReport = false
                    DispatchQueue.main.async { save(.plainText, name:"Keep-Working.txt") { copy } }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width:680,height:535)
    }

    private func shift(_ offset: Int) {
        if let target = calendar.date(byAdding: .day, value: offset, to: day) {
            day = min(Date(), max(lowerLimit, target))
        }
    }

    private func followTarget() {
        if let target = workspace.historyTarget {
            workspace.historyTarget = nil
            filter = "事件"
            pendingFocus = target.id
            let start = calendar.startOfDay(for:target.date)
            if start != day { day = start }
        }
        reload()
    }

    private func reload() {
        guard let interval = calendar.dateInterval(of:.day, for:day) else { return }
        let id = UUID()
        request = id
        let source = log
        DispatchQueue.global(qos:.userInitiated).async {
            let rows = source.entries(from: interval.start.addingTimeInterval(-ActivityLog.gapInterval),
                                      to: interval.end.addingTimeInterval(ActivityLog.gapInterval))
            let stats = HistorySummary(rows,start:interval.start,end:interval.end)
            DispatchQueue.main.async {
                guard request == id else { return }
                summary = stats
                if let target = pendingFocus {
                    pendingFocus = nil
                    if let row = stats.rows.first(where:{ $0.id == target }) {
                        selected = row.date
                        focus = row.id
                    }
                }
            }
        }
    }

    private func previousReport() {
        loadingReport = true
        let source = log
        DispatchQueue.global(qos:.userInitiated).async {
            let now = Date()
            let events = source.entries(from: now.addingTimeInterval(-Double(ActivityLog.retentionDays)*86400), to: now, eventsOnly:true)
            guard let (start,end) = HistorySummary.lastCompletedRun(in:events) else {
                DispatchQueue.main.async {
                    loadingReport = false
                    notice = tr("尚无已结束的运行记录")
                }
                return
            }
            let upper = Date(timeIntervalSinceReferenceDate: end.timeIntervalSinceReferenceDate.nextUp)
            let stats = HistorySummary(source.entries(from:start,to:end),start:start,end:upper)
            DispatchQueue.main.async { loadingReport = false; present(stats) }
        }
    }

    private func present(_ stats: HistorySummary) {
        preview = stats.report()
        showingReport = true
    }

    private func save(_ type: UTType, name: String, contents: @escaping () -> String) {
        let chooser = NSSavePanel()
        chooser.allowedContentTypes = [type]
        chooser.nameFieldStringValue = name
        chooser.begin { result in
            guard result == .OK, let url = chooser.url else { return }
            do { try contents().write(to: url, atomically:true, encoding:.utf8) }
            catch { notice = error.localizedDescription }
        }
    }
}

private struct HistoryTimeline: View {
    let summary: HistorySummary
    @Binding var selected: Date?
    private let bands = ["常驻","合盖","内屏活动"]
    private var first: Date { min(summary.rows.last?.date ?? summary.start, summary.spans.first?.start ?? summary.end) }
    private var last: Date {
        let latest = max(summary.rows.first?.date ?? summary.end, summary.spans.last?.end ?? summary.start)
        return min(latest, Date(timeIntervalSinceReferenceDate: summary.end.timeIntervalSinceReferenceDate.nextDown))
    }
    private var start: Date { max(summary.start, min(first, last.addingTimeInterval(-60))) }
    private var length: Double { max(1, last.timeIntervalSince(start)) }
    private var cursor: Date { min(last, max(start, selected ?? last)) }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(tr("运行状态")).font(.headline)
                Spacer()
                Text(tr("拖动查看当时的读数")).foregroundColor(.secondary)
                Button { selected = nil } label: { Image(systemName:"arrow.forward.to.line") }
                    .buttonStyle(.borderless).help(tr("最新读数"))
            }
            HStack(alignment:.top,spacing:12) {
                VStack(alignment:.leading,spacing:0) {
                    ForEach(bands,id:\.self) { Text(tr($0)).frame(height:19) }
                }.foregroundColor(.secondary).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth:118, alignment:.leading)
                VStack(spacing:5) {
                    GeometryReader { geo in
                        Canvas { ctx,size in draw(ctx: &ctx, size:size) }
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                                let fraction = max(0,min(1,value.location.x / max(1,geo.size.width)))
                                selected = start.addingTimeInterval(length * fraction)
                            })
                    }.frame(height:57)
                    HStack {
                        Text(start.formatted(date:.omitted,time:.standard))
                        Spacer()
                        Text(last.formatted(date:.omitted,time:.standard))
                    }.font(.caption).monospacedDigit().foregroundColor(.secondary)
                }
            }
            Divider()
            if let entry = summary.row(at:cursor) {
                details(entry)
            } else {
                Text(cursor.formatted(date:.numeric,time:.standard)+" · "+tr("此时没有可靠读数"))
                    .foregroundColor(.secondary)
            }
            Text(tr("背光未验证，采样空白时段状态未知")).font(.caption).foregroundColor(.secondary)
        }.padding(18).surface()
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize) {
        func x(_ date: Date) -> CGFloat { size.width * min(1,max(0,date.timeIntervalSince(start)/length)) }
        for i in 0..<3 {
            let rect = CGRect(x:0,y:CGFloat(i*19+3),width:size.width,height:13)
            ctx.fill(Path(roundedRect: rect,cornerRadius:3),with:.color(.secondary.opacity(0.09)))
        }
        let colors: [Color] = [.teal,.blue,.green]
        for span in summary.spans {
            let e = span.state
            let values: [Bool?] = [e.awake, e.lidClosed, e.screenAsleep == true ? false : e.panelAwake]
            for (i,value) in values.enumerated() {
                guard let value else { continue }
                let rect = CGRect(x:x(span.start), y:CGFloat(19*i + 3), width:max(0.45,x(span.end)-x(span.start)), height:13)
                let color = value ? colors[i] : .secondary.opacity(0.24)
                ctx.fill(Path(rect),with:.color(color))
            }
        }
        for event in summary.rows where event.issue && ["panel","screen"].contains(event.kind) {
            ctx.fill(Path(CGRect(x:x(event.date)-1,y:38,width:2,height:19)),with:.color(.orange))
        }
        ctx.fill(Path(CGRect(x:x(cursor)-1,y:0,width:2,height:size.height)),with:.color(.primary))
    }

    private func details(_ entry: ActivityEntry) -> some View {
        let reading = { (n: Double?) in n.map { String(format:"%.1f°C",$0) } ?? "—" }
        let speeds = { (a:[Int]) in a.isEmpty ? "—" : a.map(String.init).joined(separator:" / ") + " RPM" }
        let power = entry.powerSourceKnown == false ? tr("供电状态未知") : tr(entry.onBattery ? "电池供电" : "电源供电")
        let signal = entry.wifiRSSI.map { " \($0) dBm" } ?? ""
        let panel: String
        if entry.screenAsleep == true { panel = "显示器已睡眠" }
        else if entry.panelOnline == false { panel = "内屏离线" }
        else if entry.panelOnline == true, let active = entry.panelAwake {
            panel = active ? "内屏在线且活动" : "内屏在线但未活动"
        } else { panel = "无法读取显示器状态" }
        let lines = [
            tr("常驻") + "   " + tr(entry.awake ? "已开启" : "已关闭"),
            tr(panel),
            "CPU \(reading(entry.cpu)) · GPU \(reading(entry.gpu))",
            power + (entry.battery.map { " \($0)%" } ?? ""),
            tr("实测") + "   " + speeds(entry.rpm),
            tr("目标") + "   " + speeds(entry.targets),
            (entry.network.isEmpty ? tr("网络") + "   —" : tr(entry.network)) + signal,
            tr(entry.lidClosed.map { $0 ? "上盖已合上":"上盖已打开" } ?? "上盖状态未知")
        ]
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(entry.date.formatted(date:.numeric,time:.standard)).fontWeight(.medium).monospacedDigit()
                Text(tr(entry.title)).foregroundColor(.secondary).lineLimit(1)
            }
            LazyVGrid(columns:[GridItem(.flexible(),alignment:.leading),GridItem(.flexible(),alignment:.leading)],alignment:.leading,spacing:4) {
                ForEach(lines.indices,id:\.self) { i in
                    Text(lines[i]).monospacedDigit().font(.system(size:12)).lineLimit(2).foregroundColor(.secondary)
                }
            }
        }
    }
}
