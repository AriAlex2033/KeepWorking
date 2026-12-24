import AppKit
import SwiftUI

/// Native transient popover. Uses the workspace's measured data and actions;
/// there is no second fan controller, logging timer or power authorization path.
struct StatusDashboard: View {
    @ObservedObject var w: Workspace
    @ObservedObject var p: PowerController
    @ObservedObject var fan: CoolingController
    @ObservedObject var log: ActivityLog
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    let availableHeight: CGFloat
    let action: (Int) -> Void
    static let width: CGFloat = 392
    private var dark: Bool { scheme == .dark }
    private var mint: Color { Color(kw:dark ? 0x54e6ba : 0x007d61) }
    private var blue: Color { Color(kw:dark ? 0x7bbaff : 0x2468ca) }
    private var secondary: Color { Color(kw:dark ? 0xb4cbd6 : 0x4a6570) }
    private var base: Color { Color(kw:dark ? 0x12232e : 0xeff6f7) }
    private var chinese: Bool { Language.resolve(w.options.language) < 2 }
    private var motion: Bool { w.options.motion && !reduced }
    private var hasFanBlock: Bool { fan.hasFans || fan.canReturn || fan.sample.fanCount == nil }
    private var review: LidObservation? {
        guard !p.attention, !p.repairingPower, !(p.keepDisplayOn && !p.displayActive), !fan.needsRecovery else { return nil }
        return LidObservation.latest(log.recent)
    }
    private var controlsHeight: CGFloat { 94 }
    private var normalHeight: CGFloat {
        (hasFanBlock ? 452 : 322) + controlsHeight + (review != nil ? 16 : 0)
    }
    private var icons: [UserPrompt] {
        guard !w.options.favorites.isEmpty else { return [] }
        let favorites = Set(w.options.favorites)
        return w.promptList.filter { favorites.contains($0.id) }
    }
    private var elapsed: Date? { p.currentSessionStart }
    private var alerted: Bool { p.attention || (p.keepDisplayOn && !p.displayActive) || fan.needsRecovery }

    init(workspace: Workspace, availableHeight: CGFloat, action: @escaping (Int) -> Void) {
        w = workspace
        p = workspace.power
        fan = workspace.cooling
        log = workspace.power.log
        self.availableHeight = availableHeight
        self.action = action
    }

    var body: some View {
        Group {
            if availableHeight < normalHeight {
                ScrollView(.vertical) { dashboard }.frame(height:availableHeight)
            } else { dashboard }
        }
        .frame(width: Self.width)
        .background(LinearGradient(colors:[Color(kw:dark ? 0x153137 : 0xe3f5ef),base,base],
                                   startPoint:.topLeading,endPoint:.bottomTrailing))
        .foregroundStyle(Color(kw:dark ? 0xf2faff : 0x132e38))
        .tint(mint)
        .environment(\.interfaceMotion,motion)
        .environment(\.locale,Locale(identifier:Language.codes[Language.resolve(w.options.language)]))
        .preferredColorScheme(w.scheme)
        .onExitCommand { action(17) }
    }

    private var dashboard: some View {
        VStack(spacing:8) {
            header.frame(height:78)
            controls.frame(height:controlsHeight).panelSurface()
            performance.frame(height:120).panelSurface()
            if hasFanBlock { cooling.frame(height:122).panelSurface() }
            if let review {
                closureReview(review).frame(height:54).panelSurface()
            } else { history.frame(height:38).panelSurface() }
            toolbar.frame(height:32)
        }
        .padding(11)
        .lineLimit(1)
        .minimumScaleFactor(0.78)
        .frame(width:Self.width)
    }

    private var header: some View {
        ZStack(alignment:.leading) {
            Landscape().allowsHitTesting(false).accessibilityHidden(true)
            LinearGradient(colors:[Color(kw:dark ? 0x102f38 : 0xe8fff5).opacity(0.92),
                                   Color(kw:dark ? 0x102f38 : 0xe8fff5).opacity(0.70),.clear],
                           startPoint:.leading,endPoint:.trailing)
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:6) {
                    Image(nsImage:Artwork.icon).resizable().frame(width:29,height:29)
                    Text(appName()).font(.system(size:16,weight:.bold))
                    Spacer(minLength:15)
                    battery
                }
                HStack(alignment:.center,spacing:9) {
                    Circle().fill(alerted ? Color.orange : (elapsed != nil ? mint : secondary))
                        .frame(width:7,height:7).padding(3).background(mint.opacity(0.14),in:Circle())
                    Text(p.stateTitle).font(.system(size:12,weight:.semibold))
                    if let elapsed {
                        TimelineView(.periodic(from:.now,by:1)) { clock in
                            let string = durationText(elapsed,now:clock.date)
                            Text(string).monospacedDigit().font(.system(size:21,weight:.semibold,design:.rounded))
                                .changingReading(String(string.dropLast(2)))
                        }.help(tr(p.isEnabled ? "常驻时长" : "本次亮屏时长"))
                    } else {
                        Text(w.chip).font(.system(size:12,weight:.medium)).foregroundColor(secondary)
                    }
                }.padding(.leading,4).frame(height:24)
            }.padding(.horizontal,13)
        }
        .clipShape(RoundedRectangle(cornerRadius:17,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:17,style:.continuous).strokeBorder(.white.opacity(dark ? 0.10:0.55)))
    }

    private var battery: some View {
        let onBattery = p.snapshot.onBattery
        let value = p.snapshot.batteryPercent
        let low = onBattery && (value ?? 100) <= p.lowBatteryThreshold
        let symbol = !p.snapshot.powerSourceKnown ? "questionmark.circle" :
            (!onBattery ? "bolt.fill" : "battery.\(min(100,max(0,((value ?? 0)+12)/25*25)))")
        return HStack(spacing:4) {
            Image(systemName:symbol).font(.system(size:11,weight:.bold)).foregroundColor(low ? .orange:mint)
            Text(value.map { "\($0)%" } ?? "—").font(.system(size:12,weight:.semibold)).monospacedDigit()
        }.padding(.horizontal,8).padding(.vertical,4)
            .background(Color(kw:dark ? 0x152f3a:0xffffff).opacity(0.88),in:Capsule())
            .help(p.powerText).accessibilityElement(children:.ignore).accessibilityLabel(p.powerText)
    }

    private var controls: some View {
        VStack(spacing:0) {
            HStack(spacing:11) {
                control(false)
                Divider().frame(height:36)
                control(true)
            }.frame(height:controlsHeight-34)
            Divider()
            Button { action(15) } label: {
                HStack(spacing:6) {
                    smallInfo(p.snapshot.lidClosed == true ? "rectangle.bottomhalf.inset.filled" : "laptopcomputer",
                              p.snapshot.lidClosed.map { tr(chinese ? ($0 ? "已合盖":"已开盖") : ($0 ? "合盖中":"开盖")) } ?? "—", secondary)
                    Spacer(minLength:0)
                    smallInfo("display", p.panelSnapshot.map {
                        tr($0.hasAwakeBuiltIn ? (chinese ? "内屏活动":"内屏在线") : ($0.onlineBuiltIn == nil ? (chinese ? "内屏离线":"内屏断开"):"内屏待机"))
                    } ?? "—", p.panelSnapshot?.hasAwakeBuiltIn == true ? mint:.orange)
                    Spacer(minLength:0)
                    smallInfo("rectangle.on.rectangle",tr("外屏")+" "+(p.panelSnapshot.map { String($0.externalCount) } ?? "—"),secondary)
                    Spacer(minLength:0)
                    smallInfo(p.networkSymbol, p.shortNetwork, p.networkSymbol == "wifi.slash" ? .orange : secondary)
                }.frame(maxWidth:.infinity).contentShape(Rectangle())
            }.buttonStyle(PressFeedback()).help(p.lidText+" · "+p.panelStatus+"\n"+p.networkText)
                .accessibilityHint(tr("常驻控制")).frame(height:33)
        }.padding(.horizontal,13)
    }

    private func smallInfo(_ icon: String, _ value:String, _ ink: Color) -> some View {
        HStack(spacing:4) {
            Image(systemName:icon).font(.system(size:11,weight:.medium))
            Text(value).monospacedDigit().font(.system(size:11,weight:.medium))
        }.foregroundColor(ink)
    }

    private func control(_ screen: Bool) -> some View {
        let key = screen ? "保持屏幕常亮" : (p.phase == .recoveryRequired ? "恢复系统设置" : "永不休眠")
        let compact = screen ? "屏幕常亮" : (p.phase == .recoveryRequired || chinese ? key : "防止休眠")
        let value = screen ? p.keepDisplayOn : (p.isEnabled || p.phase == .starting)
        let tint = screen ? Color(kw:dark ? 0xffc464 : 0xd27200) : Color(kw:dark ? 0xb1a2ff : 0x6153ce)
        let subtitle = PowerSwitchCopy.subtitle(screen:screen)
        let recovery = !screen && p.phase == .recoveryRequired
        return VStack(alignment:.leading,spacing:1) {
            HStack(spacing:5) {
                Button { action(screen ? 1 : 0) } label: {
                    HStack(spacing:5) {
                        Image(systemName:screen ? "sun.max.fill":"moon.stars.fill")
                            .font(.system(size:14,weight:.medium)).foregroundColor(value ? tint : secondary)
                            .frame(width:24,height:24).background((value ? tint:secondary).opacity(value ? 0.15:0.07),in:Circle()).activationBounce(value)
                        Text(tr(compact)).font(.system(size:13,weight:.semibold))
                            .lineLimit(chinese ? 1:2).minimumScaleFactor(0.78)
                        Spacer(minLength:0)
                    }.frame(height:28).contentShape(Rectangle())
                }.buttonStyle(PressFeedback()).accessibilityHidden(true)
                    .disabled(p.isBusy || (screen && p.phase == .recoveryRequired))
                if p.phase == .recoveryRequired && !screen {
                    PanelIcon(label:tr(key),icon:"arrow.clockwise",highlighted:true) { action(0) }.disabled(p.isBusy)
                } else {
                    Toggle(tr(key),isOn:Binding(get:{ value },set:{ requested in
                        if requested != value { action(screen ? 1 : 0) }
                    })).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(mint)
                        .background(Capsule().fill(value ? mint.opacity(dark ? 0.80:0.88):Color.clear)
                            .padding(.horizontal,1.2).padding(.vertical,1.5))
                        .disabled(p.isBusy || p.phase == .recoveryRequired)
                        .accessibilityHint(PowerSwitchCopy.hint(screen:screen))
                }
            }
            if !recovery {
                Text(subtitle)
                    .font(.system(size:11)).foregroundColor(secondary)
                    .lineLimit(1).minimumScaleFactor(0.83)
                    .padding(.leading,chinese ? 29:0)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .accessibilityHidden(true)
            }
        }.frame(maxWidth:.infinity)
            .help(screen ? p.panelStatus + "\n" + PowerSwitchCopy.lidConditions : (recovery ? tr(key) : subtitle))
    }

    private var performance: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                sensor("CPU",icon:"cpu",color:mint,temperature:fan.cpuTemperature,index:0,load:5)
                Divider().frame(height:63)
                sensor("GPU",icon:"memorychip",color:blue,temperature:fan.gpuTemperature,index:1,load:12)
            }.frame(height:86)
            Divider()
            HStack(spacing:12) {
                reading("memorychip",name:"活跃内存",index:6,unit:"GiB")
                Divider().frame(height:13)
                reading("bolt",name:chinese ? "即时功耗":"总功耗",index:13,unit:"W")
            }.frame(height:33)
        }.padding(.horizontal,13)
    }

    private func reading(_ icon:String, name:String, index:Int, unit:String) -> some View {
        HStack(spacing:5) {
            Image(systemName:icon).font(.system(size:11,weight:.medium)).foregroundColor(secondary)
            Text(tr(name)).font(.system(size:11,weight:.medium)).foregroundColor(secondary)
            Spacer(minLength:0)
            Text(w.values[index].last.map { String(format:"%.1f ",$0)+unit } ?? "—")
                .font(.system(size:12,weight:.semibold)).monospacedDigit().fixedSize()
        }.frame(maxWidth:.infinity)
    }

    private func sensor(_ name:String, icon:String, color:Color, temperature:Double?, index:Int, load:Int) -> some View {
        let percent = w.values[load].last.map { String(format:"%.0f%%",$0) } ?? "—"
        let degrees = temperature.map { String(format:"%.0f",$0) } ?? "—"
        return VStack(alignment:.leading,spacing:1) {
            HStack(spacing:5) {
                Image(systemName:icon).foregroundColor(color)
                Text(name).fontWeight(.semibold)
                Spacer(minLength:0)
                Text(tr("占用")+" "+percent).foregroundColor(secondary).font(.system(size:11,weight:.medium)).monospacedDigit()
            }.font(.system(size:12,weight:.medium))
            HStack(alignment:.firstTextBaseline,spacing:3) {
                Text(degrees).font(.system(size:23,weight:.semibold,design:.rounded)).monospacedDigit()
                Text("°C").font(.system(size:12,weight:.medium)).foregroundColor(secondary)
            }
            PanelTrace(samples: w.values[index], color: color)
                .frame(height:22).accessibilityHidden(true)
        }.frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(tr(MetricCard.names[index])+" "+degrees+" °C, "+tr(MetricCard.names[load])+" "+percent)
            .help(tr("最近的温度变化"))
    }

    private var cooling: some View {
        let controlledElsewhere = fan.mode == .automatic && !fan.canReturn && (fan.sample.modes.contains(1) || fan.sample.testMode == 1)
        let status = fan.controlProgress ?? (controlledElsewhere ? tr("仅监测") :
            (fan.canControl || fan.canReturn ? (fan.runningCurveName ?? FanStrings.mode(fan.mode)) : tr("仅监测")))
        return VStack(spacing:6) {
            Button { action(9) } label: {
                HStack(spacing:5) {
                    Text(tr("风扇控制")).font(.system(size:12,weight:.semibold)).fixedSize()
                    Spacer(minLength:3)
                    if fan.busy { ProgressView().controlSize(.mini) }
                    Text(status).foregroundColor(fan.needsRecovery ? .orange:secondary).font(.system(size:11,weight:.medium))
                    Image(systemName:"chevron.right").font(.system(size:10,weight:.bold)).foregroundColor(secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(PressFeedback()).help(fan.status)
            HStack(spacing:12) {
                gauge(0,tint:mint)
                if max(fan.sample.fanCount ?? 2,fan.speeds.count) > 1 {
                    Divider().frame(height:29)
                    gauge(1,tint:blue)
                }
            }.frame(height:43)
            HStack(spacing:6) {
                Button { action(3) } label: {
                    chip("系统自动",icon:"arrow.triangle.2.circlepath",
                         active:fan.mode == .automatic && !fan.busy && !controlledElsewhere && fan.sample.free && !fan.needsRecovery)
                }.buttonStyle(PressFeedback()).disabled(!fan.canReturn).help(tr("交还系统控制"))
                Menu {
                    ForEach(CoolingCurve.names.indices,id:\.self) { index in
                        Button(tr(CoolingCurve.names[index])) { action(10+index) }.disabled(!fan.canControl)
                    }
                    Divider()
                    Button(tr("风扇曲线编辑器")) { action(9) }
                } label: {
                    chip(chinese ? "温控曲线":"智能曲线",icon:"waveform.path",active:fan.mode == .curve,expand:true)
                }.menuStyle(.button).buttonStyle(PressFeedback()).menuIndicator(.hidden)
                    .frame(maxWidth:.infinity).accessibilityLabel(tr("温控曲线"))
                let full = fan.mode == .full
                Button { action(full ? 3 : 2) } label: {
                    chip(chinese ? (full ? "退出满速" : "一键满速") : (full ? "取消满速" : "风扇全速"),icon:"bolt.fill",active:full)
                }.buttonStyle(PressFeedback()).disabled(full ? !fan.canReturn : !fan.canControl)
                    .help(tr(full ? "交还系统控制" : "每台风扇使用各自上限"))
            }
        }.padding(.horizontal,13)
    }

    private func chip(_ name:String,icon:String,active:Bool,expand:Bool=false) -> some View {
        HStack(spacing:4) {
            Image(systemName:icon).font(.system(size:11,weight:.semibold))
            Text(tr(name)).font(.system(size:11.5,weight:.semibold)).minimumScaleFactor(0.75)
            if expand { Image(systemName:"chevron.down").font(.system(size:8,weight:.bold)) }
        }
        .foregroundColor(active ? mint : secondary)
        .padding(.horizontal,5).frame(maxWidth:.infinity,minHeight:27)
        .background(active ? mint.opacity(0.15) : secondary.opacity(0.095), in:Capsule())
        .overlay(Capsule().strokeBorder(active ? mint.opacity(0.27):Color.clear))
        .contentShape(Capsule())
        .accessibilityAddTraits(active ? .isSelected:[])
    }

    private func gauge(_ index:Int,tint:Color) -> some View {
        let rpm = fan.speeds.indices.contains(index) ? fan.speeds[index] : nil
        let upper = fan.ranges.indices.contains(index) ? fan.ranges[index].upperBound : nil
        let fraction = CGFloat(min(1,max(0,Double(rpm ?? 0)/Double(max(1,upper ?? 1)))))
        let label = fan.sample.fanCount == 1 ? tr("实际转速") : FanStrings.fan(index)
        let target = fan.targets.indices.contains(index) ? FanStrings.rpm(fan.targets[index])+" RPM" : "—"
        return HStack(spacing:9) {
            ZStack {
                Circle().stroke(tint.opacity(0.17),lineWidth:3.1)
                if rpm != nil, (upper ?? 0) > 0 {
                    Circle().trim(from:0,to:fraction).stroke(tint,style:StrokeStyle(lineWidth:3.1,lineCap:.round))
                        .rotationEffect(.degrees(-90))
                        .animation(motion ? .easeInOut(duration:0.32):nil,value:fraction)
                }
                LiveFanSymbol(rpm:rpm,color:tint,size:19)
            }.frame(width:34,height:34)
            VStack(alignment:.leading,spacing:1) {
                Text(label).font(.system(size:11,weight:.medium)).foregroundColor(secondary)
                HStack(alignment:.firstTextBaseline,spacing:3) {
                    Text(FanStrings.rpm(rpm)).monospacedDigit().font(.system(size:18,weight:.semibold,design:.rounded))
                    Text("RPM").font(.system(size:10,weight:.semibold)).foregroundColor(secondary)
                }
            }
        }.padding(.leading,2).frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.combine)
            .help(tr("目标转速")+" "+target+" · "+tr("实际转速")+" "+FanStrings.rpm(rpm)+" RPM")
    }

    private func closureReview(_ last:LidObservation) -> some View {
        let warning = Color(kw:dark ? 0xffb254 : 0xa6470c)
        let time = last.date.formatted(date:Calendar.current.isDateInToday(last.date) ? .omitted:.numeric,time:.standard)
        let sleepText:String, sleepIcon:String, sleepInk:Color
        switch last.sleep {
        case .noneLogged:
            sleepText = tr("无休眠记录")
            sleepIcon = "checkmark.circle.fill"
            sleepInk = mint
        case .slept:
            sleepText = tr("已记录系统休眠")
            sleepIcon = "moon.fill"
            sleepInk = warning
        case .pending:
            sleepText = tr("合盖监测中")
            sleepIcon = "waveform.path.ecg"
            sleepInk = secondary
        case .incomplete:
            sleepText = tr("记录不完整")
            sleepIcon = "questionmark.circle"
            sleepInk = secondary
        }
        let panelText:String, panelInk:Color
        switch last.outcome {
        case .powerCut(let duration):
            panelText = tr("内屏断电") + (duration.map { "  " + LidObservation.interval($0) } ?? "")
            panelInk = warning
        case .reconnected(let length):
            panelText = tr("内屏重连")+"  "+LidObservation.interval(length)
            panelInk = secondary
        case .interrupted:
            let off = last.displayRequested == false
            panelText = tr(off ? "常亮未开 · 内屏离线" : "曾检测到内屏离线")
            panelInk = off ? secondary : warning
        case .underObservation: panelText = tr("未记录到内屏离线"); panelInk = secondary
        case .unknown, .slept: panelText = tr("内屏状态未知"); panelInk = secondary
        }
        let total = last.lengthText.map { tr("合盖时长")+"  "+$0 }
        return Button {
            w.historyTarget = log.recent.first { $0.id == last.focusID }
            action(8)
        } label: {
            HStack(spacing:7) {
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:6) {
                        Image(systemName:"clock.arrow.circlepath").frame(width:14).foregroundColor(secondary)
                        Text(tr("上次合盖")+"  "+time)
                        Spacer(minLength:0)
                        if let total { Text(total).foregroundColor(secondary) }
                    }
                    HStack(spacing:5) {
                        Image(systemName:sleepIcon).frame(width:14).foregroundColor(sleepInk)
                        Text(sleepText).foregroundColor(sleepInk)
                        Spacer(minLength:0)
                        Image(systemName:"display").foregroundColor(panelInk)
                        Text(panelText).foregroundColor(panelInk).fontWeight(.semibold)
                    }
                }.font(.system(size:11.5,weight:.medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.76)
                Image(systemName:"chevron.right").font(.system(size:10,weight:.bold)).foregroundColor(secondary)
            }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle()).padding(.horizontal,13)
        }.buttonStyle(PressFeedback())
            .accessibilityLabel([tr("上次合盖")+"  "+time,total,sleepText,panelText,last.context].compactMap{$0}.joined(separator:" · "))
            .help([last.context,tr("运行记录")+" · "+tr("背光未验证。内屏状态仅代表系统报告。")].compactMap{$0}.joined(separator:"\n"))
    }

    private var history: some View {
        let entry = log.recent.first
        let warning = log.recent.first(where: { $0.issue })
        let text: String
        let icon: String
        let title: String
        let tint: Color
        let destination: Int
        if p.attention || p.repairingPower || (p.keepDisplayOn && !p.displayActive) {
            title = tr("常驻控制")
            text = p.keepDisplayOn && !p.displayActive && !p.attention ? tr(p.locked ? "屏幕已锁定":"常亮请求失效") : p.detail
            icon = "exclamationmark.triangle.fill"
            tint = .orange
            destination = 15
        } else if fan.needsRecovery {
            title = tr("风扇控制")
            text = fan.status
            icon = "exclamationmark.triangle.fill"
            tint = .orange
            destination = 9
        } else {
            title = tr("最近动态")
            text = entry.map { tr($0.title)+"  "+$0.date.formatted(date:.omitted,time:.standard) } ?? tr("暂无记录")
            icon = "clock.arrow.circlepath"
            tint = entry?.issue == true ? .orange:secondary
            destination = 8
        }
        return Button { action(destination) } label: {
            HStack(spacing:6) {
                Image(systemName:icon).foregroundColor(tint).font(.system(size:12,weight:.medium))
                Text(title).font(.system(size:11.5,weight:.medium)).monospacedDigit()
                Spacer(minLength:0)
                Text(text).font(.system(size:11.5,weight:.medium)).foregroundColor(tint).monospacedDigit().lineLimit(2)
                Image(systemName:"chevron.right").font(.system(size:10,weight:.bold)).foregroundColor(secondary)
            }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle()).padding(.horizontal,13)
        }.buttonStyle(PressFeedback())
            .help(([title+" · "+text, tr("背光未验证。内屏状态仅代表系统报告。")] +
                   (warning.map { [tr("最近异常")+" · "+tr($0.title)+"  "+$0.date.formatted()] } ?? [])).joined(separator:"\n"))
    }

    private var toolbar: some View {
        HStack(spacing:7) {
            Button { action(4) } label: {
                HStack(spacing:6) {
                    Image(systemName:"macwindow").font(.system(size:13,weight:.semibold))
                    Text(tr(chinese ? "打开主窗口":"主窗口")).font(.system(size:12,weight:.semibold))
                }
                .padding(.horizontal,13).frame(height:30)
                .background(mint.opacity(dark ? 0.16:0.13),in:Capsule())
                .foregroundColor(mint).contentShape(Capsule())
            }.buttonStyle(PressFeedback()).help(tr("打开主窗口")).accessibilityLabel(tr("打开主窗口"))
            Spacer(minLength:0)
            PanelIcon(label:tr(w.options.floating ? "隐藏悬浮窗":"显示悬浮窗"),icon:"pip",highlighted:w.options.floating) { action(6) }
            PanelIcon(label:tr("提示词"), icon:"text.bubble") { action(5) }
            if !w.options.favorites.isEmpty {
                Menu {
                    ForEach(icons) { prompt in
                        Button(prompt.title) { w.copyPrompt(prompt); action(17) }
                    }
                    Divider()
                    Button(tr("提示词")) { action(5) }
                } label: {
                    Image(systemName:"star.fill").foregroundColor(.orange).frame(width:25,height:30)
                }.menuStyle(.button).buttonStyle(PressFeedback()).menuIndicator(.hidden).fixedSize().help(tr("收藏")).accessibilityLabel(tr("收藏"))
            }
            PanelIcon(label:tr("设置"),icon:"gearshape") { action(7) }
            Divider().frame(height:16).padding(.horizontal,2)
            PanelIcon(label:tr("恢复并退出"),icon:"power",danger:true) { action(16) }
        }.padding(.horizontal,2).foregroundColor(secondary)
    }
}

private struct PanelIcon: View {
    var label: String
    var icon: String
    var highlighted = false
    var danger = false
    var action: () -> Void
    @State private var over = false
    @Environment(\.interfaceMotion) private var motion
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let ink = danger && over ? Color.red : (highlighted ? (scheme == .dark ? Color.mint : Color(kw:0x007d61)) : Color.secondary)
        return Button(action:action) {
            Image(systemName:icon).font(.system(size:14,weight:.medium))
                .foregroundColor(ink)
                .frame(width:30,height:30)
                .background(ink.opacity(over || highlighted ? 0.14:0),in:Circle())
                .scaleEffect(motion && over ? 1.07:1)
                .contentShape(Circle())
        }.buttonStyle(PressFeedback()).onHover { over = $0 }
            .animation(motion ? InteractionMotion.touch:nil,value:over)
            .help(label).accessibilityLabel(label)
    }
}

private struct PanelSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content:Content) -> some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius:16,style:.continuous)
        content.frame(maxWidth:.infinity)
            .background(Color(kw:dark ? 0x203541:0xffffff).opacity(dark ? 0.91:0.93),in:shape)
            .overlay(shape.strokeBorder(Color(kw:dark ? 0xc1f8ef:0x184650).opacity(dark ? 0.09:0.075),lineWidth:0.75))
    }
}
private extension View {
    func panelSurface() -> some View { modifier(PanelSurface()) }
}

private struct PanelTrace: View {
    var samples: [Double]
    var color: Color
    var body: some View {
        Canvas { context, size in
            guard let low = samples.min(), let high = samples.max(), !samples.isEmpty else { return }
            let width = size.width - 6, height = size.height - 6
            let mid = (high + low) / 2, range = max(6,high - low)
            let coords = samples.enumerated().map { i, value in
                CGPoint(x: 3 + width * CGFloat(i+1) / CGFloat(samples.count),
                        y: 3 + height * CGFloat(0.5 - (value-mid)/range))
            }
            guard let first = coords.first, let last = coords.last else { return }
            var line = Path()
            line.move(to:first)
            for (a,b) in zip(coords,coords.dropFirst()) {
                let x = (a.x+b.x)*0.5
                line.addCurve(to:b,control1:CGPoint(x:x,y:a.y),control2:CGPoint(x:x,y:b.y))
            }
            var fill = line
            fill.addLine(to:CGPoint(x:last.x,y:size.height))
            fill.addLine(to:CGPoint(x:first.x,y:size.height))
            fill.closeSubpath()
            context.fill(fill,with:.linearGradient(Gradient(colors:[color.opacity(0.31),color.opacity(0.01)]),
                                                    startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
            context.stroke(line,with:.color(color),style:.init(lineWidth:1.5,lineCap:.round,lineJoin:.round))
            context.fill(Path(ellipseIn:CGRect(x:last.x-2.5,y:last.y-2.5,width:5,height:5)),with:.color(color))
        }
    }
}
