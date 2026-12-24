import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FanPage: View {
    @ObservedObject var cooling: CoolingController
    @StateObject private var editor: FanEditor

    @MainActor init(cooling: CoolingController) {
        self.cooling = cooling
        _editor = StateObject(wrappedValue: FanEditor.shared(cooling))
    }

    var body: some View {
        FanWorkspace(cooling: cooling, editor: editor, expanded: false)
    }
}

private struct FanCard: ViewModifier {
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency

    func body(content: Content) -> some View {
        let background = scheme == .dark ? Color(red: 0.12, green: 0.195, blue: 0.24) : Color.white
        let box = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .background(background.opacity(reduceTransparency ? 1 : 0.94), in: box)
            .overlay(box.strokeBorder(Color.primary.opacity(0.085), lineWidth: 1))
            .shadow(color: .black.opacity(0.035), radius: 3, y: 2)
    }
}

/// A numeric field stores incomplete input locally; the profile is changed once on
/// Return or focus loss. Invalid input reverts to the actual normalized value.
private struct FanNumberField: View {
    let value: Int
    let unit: String
    var request: Int = 0
    let commit: (Int) -> Void
    @State private var digits = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("", text: $digits)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .multilineTextAlignment(.center)
                .frame(width: unit == "RPM" ? 49 : 34)
                .focused($focused)
                .accessibilityLabel(unit)
                .onSubmit { focused = false }
            Text(unit).foregroundColor(.secondary).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8).frame(height: 29)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(focused ? Color.accentColor : .clear))
        .onAppear { digits = String(value) }
        .onChange(of: value) { updated in if !focused { digits = String(updated) } }
        .onChange(of: request) { _ in focused = true }
        .onChange(of: focused) { editing in
            if !editing {
                if let number = Int(digits.trimmingCharacters(in: .whitespaces)), number != value {
                    commit(number)
                }
                digits = String(value)
            }
        }
        .onExitCommand { digits = String(value); focused = false }
    }
}

struct FanWorkspace: View {
    @ObservedObject var cooling: CoolingController
    @ObservedObject var editor: FanEditor
    let expanded: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.interfaceMotion) private var motion
    @State private var precision = 0
    @State private var saveSheet = false
    @State private var name = ""
    @State private var makingCopy = false
    @State private var removeSheet = false
    @State private var error = false

    private var accent: Color {
        scheme == .dark ? Color(red: 0.31, green: 0.84, blue: 0.72) : Color(red: 0, green: 0.52, blue: 0.44)
    }
    private var profile: CoolingProfile { cooling.draft }
    private var curveMode: Bool { editor.editableMode == .curve }
    private var saved: Bool { cooling.saved.contains { $0.id == profile.id } }
    private var profileName: String {
        if saved { return profile.name }
        return FanStrings.presets.contains(profile.name) ? tr(profile.name) : profile.name
    }
    private var mayApply: Bool {
        cooling.canControl && (!curveMode || editor.temperature != nil)
            && editor.limits.upperBound > editor.limits.lowerBound
            && cooling.validated(profile) != nil
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    controls
                    Label(cooling.status, systemImage: cooling.needsRecovery ? "exclamationmark.triangle" : "info.circle")
                        .font(.system(size:12,weight:.medium))
                        .foregroundColor(cooling.needsRecovery ? .orange : .secondary)
                        .fixedSize(horizontal:false,vertical:true)
                        .padding(.horizontal,3).padding(.top,-4)
                    readings
                    ZStack(alignment:.topLeading) {
                        if curveMode {
                            curveCard(height: max(240, geometry.size.height - 390))
                                .transition(motion ? .opacity.combined(with:.offset(x:9)):.identity)
                        } else {
                            fixedCard.transition(motion ? .opacity.combined(with:.offset(x:-9)):.identity)
                        }
                    }.animation(motion ? InteractionMotion.reveal:nil,value:curveMode)
                    footer
                    help
                }
                .padding(.horizontal, 2).padding(.bottom, 4)
            }
        }
        .tint(accent)
        .onChange(of: cooling.draft) { _ in editor.syncExternalDraft() }
        .onAppear { editor.syncExternalDraft() }
        .sheet(isPresented: $saveSheet) { saveForm }
        .alert(tr("删除配置"), isPresented: $removeSheet) {
            Button(tr("取消"), role: .cancel) { }
            Button(tr("删除"), role: .destructive) { cooling.remove(profile.id) }
        } message: { Text(profileName) }
        .alert(tr("无法处理风扇配置"), isPresented: $error) {
            Button(tr("确定"), role: .cancel) { }
        } message: {
            Text(tr("请检查文件格式、曲线数值和读写权限。"))
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                if cooling.busy {
                    ProgressView().controlSize(.small).frame(width:15)
                } else {
                    Circle().fill(cooling.canControl ? accent : Color.orange).frame(width: 7, height: 7)
                }
                Text(cooling.controlProgress ?? (cooling.canControl ? FanStrings.mode(cooling.mode) : tr("仅监测")))
                    .font(.system(size: 12, weight: .semibold))
            }
            .help(cooling.status)
            Spacer(minLength: 4)
            if cooling.canTest {
                Button(tr("测试调速")) { cooling.testFans() }
                    .help(tr("短暂提速后恢复系统自动"))
            }
            Button(tr("系统自动")) { cooling.returnToSystem() }
                .disabled(!cooling.canReturn)
                .help(tr("交还系统控制"))
            Picker("", selection: Binding(get: { editor.editableMode }, set: editor.chooseMode)) {
                Text(tr("固定转速")).tag(CoolingMode.fixed)
                Text(tr("曲线调速")).tag(CoolingMode.curve)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            Button {
                if cooling.mode == .full { cooling.automatic() } else { cooling.fullSpeed() }
            } label: {
                Label(cooling.mode == .full ? tr("退出满速") : tr("一键满速"), systemImage: "wind")
            }
            .buttonStyle(.borderedProminent)
            .disabled(cooling.busy || (!cooling.canControl && cooling.mode != .full))
            .help(cooling.status)
            .accessibilityHint(tr("每台风扇使用各自上限"))
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .controlSize(.large)
    }

    private var readings: some View {
        HStack(spacing: 14) {
            meter("thermometer.medium", .orange, tr("芯片温度"),
                  editor.temperature.map { String(Int($0.rounded())) } ?? "—", unit: "°C",
                  detail: FanStrings.source(profile.source))
            Divider().frame(height: 48)
            fanMeter(0)
            if editor.dual {
                Divider().frame(height: 48)
                fanMeter(1)
                laneMenu
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .modifier(FanCard())
    }

    private func meter(_ icon: String, _ color: Color, _ title: String, _ value: String,
                       unit: String, detail: String, rpm:Int? = nil) -> some View {
        HStack(spacing: 10) {
            Group {
                if icon == "fanblades" { LiveFanSymbol(rpm:rpm,color:color,size:23) }
                else { Image(systemName: icon) }
            }.font(.system(size: 21, weight: .medium)).foregroundColor(color)
                .frame(width: 39, height: 39).background(color.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundColor(.secondary).font(.system(size: 12, weight: .medium))
                HStack(alignment: .lastTextBaseline, spacing: 3) {
                    Text(value).font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                        .changingReading(cooling.mode.rawValue)
                    Text(unit).foregroundColor(.secondary).font(.system(size: 11, weight: .semibold))
                }
                Text(detail).foregroundColor(.secondary).font(.system(size: 10.5)).help(detail)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func fanMeter(_ index: Int) -> some View {
        let rpm = cooling.speeds.indices.contains(index) ? cooling.speeds[index] : nil
        let target = cooling.targets.indices.contains(index) ? cooling.targets[index] : nil
        let label = editor.dual ? FanStrings.fan(index) : tr("实际转速")
        return meter("fanblades", index == 0 ? accent : .blue, label,
                     FanStrings.rpm(rpm), unit: "RPM", detail: "\(tr("目标转速")) \(FanStrings.rpm(target))",rpm:rpm)
    }

    private var laneMenu: some View {
        Menu {
            Button(tr("双扇联动")) { editor.selectFan(nil) }.disabled(!editor.mayLink)
            Divider()
            ForEach(0..<2, id: \.self) { lane in
                Button(FanStrings.fan(lane)) { editor.selectFan(lane) }
            }
        } label: {
            Label(editor.linked ? tr("双扇联动") : FanStrings.fan(editor.index),
                  systemImage: editor.linked ? "link" : "fanblades")
        }
        .fixedSize()
        .help(editor.mayLink ? tr("选择左右风扇可分别编辑") : tr("转速范围不重叠，请分别编辑"))
    }

    private func curveCard(height: CGFloat) -> some View {
        VStack(spacing: 9) {
            tools
            legend
            FanChart(editor: editor, cooling: cooling, editPoint: {
                DispatchQueue.main.async { precision += 1 }
            })
            .frame(maxWidth: .infinity).frame(height: height)
            Divider()
            nodeBar
        }
        .padding(.horizontal, 17).padding(.vertical, 14)
        .modifier(FanCard())
    }

    private var tools: some View {
        HStack(spacing: 9) {
            Text(curveMode ? tr("温控曲线") : tr("固定转速")).font(.system(size: 16, weight: .semibold))
                .layoutPriority(1)
            profileMenu
            if curveMode {
                Menu {
                    ForEach(CoolingSource.allCases, id: \.rawValue) { source in
                        Button(FanStrings.source(source)) { editor.chooseSource(source) }
                    }
                } label: { Text(FanStrings.source(profile.source)) }
                .help(FanStrings.source(profile.source))
                Menu {
                    ForEach(CoolingResponse.allCases, id: \.rawValue) { response in
                        Button(FanStrings.response(response)) { editor.chooseResponse(response) }
                    }
                } label: { Label(FanStrings.response(profile.response), systemImage: "waveform") }
                .help(tr("降速响应"))
            }
            Spacer(minLength: 0)
            glyph("arrow.uturn.backward", tr("撤销"), action: editor.undo).disabled(!editor.canUndo)
            glyph("arrow.uturn.forward", tr("重做"), action: editor.redo).disabled(!editor.canRedo)
            actions
            Divider().frame(height: 18)
            if expanded {
                glyph("arrow.down.right.and.arrow.up.left", tr("收起"), action: editor.closeWindow)
            } else {
                glyph("arrow.up.left.and.arrow.down.right", tr("独立编辑器"), action: editor.openWindow)
            }
        }
        .controlSize(.regular).lineLimit(1).minimumScaleFactor(0.8)
    }

    private func glyph(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var profileMenu: some View {
        Menu {
            ForEach(FanStrings.presets.indices, id: \.self) { i in
                Button(tr(FanStrings.presets[i])) { editor.load(cooling.preset(i)) }
            }
            if !cooling.saved.isEmpty {
                Divider()
                ForEach(cooling.saved) { saved in
                    Button(saved.name) { editor.load(saved) }
                }
            }
            Divider()
            management
        } label: { Text(profileName) }
        .frame(maxWidth: 152, alignment: .leading)
        .help(profileName)
    }

    private var actions: some View {
        Menu {
            management
            if curveMode {
                Divider()
                Button(tr("重置拉杆")) { editor.resetHandles() }.disabled(editor.point.kind != .bezier)
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .frame(width: 23).help(tr("管理配置")).accessibilityLabel(tr("管理配置"))
    }

    @ViewBuilder private var management: some View {
        Button(tr("保存配置…")) { showSave(copy: false) }
        Button(tr("保存副本…")) { showSave(copy: true) }
        Button(tr("导入配置…")) { importProfile() }
        Button(tr("导出配置…")) { exportProfile() }
        Button(tr("删除配置"), role: .destructive) { removeSheet = true }.disabled(!saved)
    }

    private var legend: some View {
        HStack(spacing: 9) {
            Text(tr("转速") + " (RPM)")
            Spacer(minLength: 0)
            Image(systemName: "minus").foregroundColor(.blue)
            Text(tr("当前温度"))
            Text(editor.temperature.map { "\(Int($0.rounded()))°C" } ?? "—").bold()
            Image(systemName: "minus").foregroundColor(accent)
            Text(tr("曲线目标"))
            Text(editor.temperature.map { FanStrings.rpm(Int(editor.curve.rpm(at: $0).rounded())) + " RPM" } ?? "—").bold()
        }
        .font(.system(size: 11.5)).foregroundColor(.secondary).monospacedDigit().lineLimit(1)
    }

    private var nodeBar: some View {
        let p = editor.point
        return HStack(spacing: 9) {
            Menu {
                ForEach(Array(editor.curve.points.enumerated()), id: \.element.id) { i, point in
                    let label = "\(i+1)    \(Int(point.temperature))°C  ·  \(Int(point.rpm)) RPM"
                    Button(label) { editor.selection = i }
                }
            } label: { Text("\(tr("节点")) \(editor.pointIndex+1)").fontWeight(.semibold) }
            .fixedSize()
            FanNumberField(value: Int(p.temperature.rounded()), unit: "°C", request: precision) { value in
                if editor.point.id == p.id { editor.movePoint(temperature: Double(value), rpm: editor.point.rpm) }
            }
            .id(p.id)
            FanNumberField(value: Int(p.rpm.rounded()), unit: "RPM") { value in
                if editor.point.id == p.id { editor.movePoint(temperature: editor.point.temperature, rpm: Double(value)) }
            }
            .id("rpm-\(p.id)")
            Spacer(minLength: 4)
            Picker("", selection: Binding(get: { editor.point.kind }, set: editor.shape)) {
                ForEach(CoolingShape.allCases, id: \.rawValue) { kind in
                    Text(FanStrings.shape(kind)).tag(kind)
                }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            .help(tr("手动模式可拖动贝塞尔拉杆"))
            glyph(p.linked ? "link" : "link.badge.plus", tr("联动拉杆"), action: editor.linkHandles)
                .foregroundColor(p.linked ? accent : .secondary)
                .disabled(p.kind == .line)
            glyph("trash", tr("删除节点"), action: editor.removePoint).disabled(!editor.canDelete)
        }
    }

    private var fixedCard: some View {
        VStack(alignment: .leading, spacing: 20) {
            tools
            Divider()
            let range = editor.limits
            let rpm = profile.fixed[editor.index]
            HStack(spacing: 14) {
                Label(tr("目标转速"), systemImage: "speedometer").font(.headline)
                Slider(value: Binding(get: { Double(profile.fixed[editor.index]) },
                                      set: { editor.setFixed(Int($0.rounded())) }),
                       in: Double(range.lowerBound)...Double(max(range.lowerBound + 1, range.upperBound)),
                       onEditingChanged: { editing in
                           if editing { editor.beginGesture() } else { editor.finishGesture() }
                       })
                .accessibilityLabel(tr("固定转速"))
                FanNumberField(value: rpm, unit: "RPM", commit: editor.setFixed).id(editor.index)
                Stepper("", onIncrement: { editor.setFixed(rpm + 50) },
                        onDecrement: { editor.setFixed(rpm - 50) }).labelsHidden()
            }
            Text(tr("可编辑范围") + "  \(range.lowerBound) – \(range.upperBound) RPM")
                .font(.callout).foregroundColor(.secondary)
            if editor.dual && !editor.linked {
                HStack(spacing: 24) {
                    ForEach(0..<2, id: \.self) { n in
                        Button("\(FanStrings.fan(n))   \(FanStrings.rpm(profile.fixed[n])) RPM") {
                            editor.selectFan(n)
                        }
                        .foregroundColor(editor.index == n ? accent : .primary)
                    }
                }
            }
        }
        .padding(18).modifier(FanCard())
    }

    private var previewText: String {
        if editor.dual && !editor.linked {
            return "\(FanStrings.rpm(editor.preview(0))) / \(FanStrings.rpm(editor.preview(1))) RPM"
        }
        return "\(FanStrings.rpm(editor.preview(0))) RPM"
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if curveMode {
                Label(tr("模拟温度"), systemImage: "gauge.with.dots.needle.67percent")
                Text("\(Int(editor.sample))°C").foregroundColor(accent)
                    .monospacedDigit().frame(minWidth: 42)
                Slider(value: Binding(get: { editor.sample }, set: { editor.sample = $0.rounded() }), in: 20...110)
                    .accessibilityLabel(tr("模拟温度")).frame(minWidth: 70, maxWidth: 215)
                Text(previewText).monospacedDigit().help(tr("模拟目标转速"))
            }
            Spacer(minLength: 0)
            Button(tr("重置"), action: editor.reset)
            Button(curveMode ? tr("应用曲线") : tr("应用转速")) {
                guard mayApply else { return }
                var selected = profile
                selected.mode = editor.editableMode
                cooling.apply(selected)
            }
            .buttonStyle(.borderedProminent).disabled(!mayApply)
            .help(mayApply ? tr("应用到风扇") : cooling.status)
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.8)
        .controlSize(.large)
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 4) {
            if curveMode {
                Label(tr("双击加点或编辑，拖动拉杆调整弧度。模拟不会改变转速。"), systemImage: "cursorarrow.click")
                    .fixedSize(horizontal: false, vertical: true)
                    .help(tr("方向键微调，Shift 加大步长，Option 单独调整拉杆，Delete 删除。"))
            }
        }
        .font(.system(size: 11.5)).foregroundColor(.secondary)
    }

    private func showSave(copy: Bool) {
        makingCopy = copy
        name = copy ? profileName + " " + tr("副本") : profileName
        saveSheet = true
    }

    private var saveForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(makingCopy ? tr("保存副本…") : tr("保存配置…")).font(.title3.bold())
            TextField(tr("配置名称"), text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(tr("取消")) { saveSheet = false }.keyboardShortcut(.cancelAction)
                Button(tr("保存")) {
                    let success = editor.save(name: name, copy: makingCopy)
                    saveSheet = false
                    if !success { DispatchQueue.main.async { error = true } }
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 64)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 380)
    }

    private func exportProfile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = profileName.replacingOccurrences(of: "/", with: "-") + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(profile).write(to: url, options: .atomic)
        } catch { self.error = true }
    }

    private func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: 1_048_577), data.count <= 1_048_576 else {
                error = true
                return
            }
            var imported = try JSONDecoder().decode(CoolingProfile.self, from: data)
            imported.id = UUID()
            guard imported.mode == .fixed || imported.mode == .curve,
                  let verified = cooling.validated(imported) else { error = true; return }
            editor.load(verified)
        } catch { self.error = true }
    }
}
