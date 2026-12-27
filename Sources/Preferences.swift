import SwiftUI
import Combine
import ServiceManagement
import UniformTypeIdentifiers

struct IntroView: View {
    @EnvironmentObject var w: Workspace
    @EnvironmentObject var p: PowerController
    @EnvironmentObject var c: CoolingController
    @State var second = false
    @State var awake = false
    @State var screen = false
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Image(nsImage:Artwork.icon).resizable().frame(width:54,height:54)
                Text(tr(second ? "选择功能":"设备检测")).font(.title.bold())
                Spacer()
                Text(second ? "2 / 2":"1 / 2").foregroundColor(.secondary)
            }
            if second {
                Toggle(isOn:$awake) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(tr("永不休眠")).fontWeight(.semibold)
                        Text(PowerSwitchCopy.subtitle(screen:false)).font(.callout).foregroundColor(.secondary)
                    }
                }.toggleStyle(.switch)
                Toggle(isOn:$screen) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(tr("保持屏幕常亮")).fontWeight(.semibold)
                        Text(PowerSwitchCopy.subtitle(screen:true)).font(.callout).foregroundColor(.secondary)
                    }
                }.toggleStyle(.switch).help(PowerSwitchCopy.lidConditions)
                    .accessibilityHint(PowerSwitchCopy.lidConditions)
                #if SHARED_CONTROL
                Text(tr(SharedControl.shared.state.key)).foregroundColor(.secondary)
                #else
                Text(tr("开启常驻时，macOS 会请求管理员授权。")).foregroundColor(.secondary)
                #endif
                VentilationNote()
            } else {
                Label("\(w.model)  ·  \(w.chip)",systemImage:"laptopcomputer")
                Label(p.panelStatus,systemImage:"display")
                Label(c.status,systemImage:"fanblades")
                Text(tr("背光未验证。内屏状态仅代表系统报告。")).foregroundColor(.secondary)
            }
            Divider()
            HStack {
                Button(tr("跳过")) { w.finishIntro() }
                Spacer()
                if second { Button(tr("上一步")) { second = false } }
                Button(tr(second ? "完成":"下一步")) {
                    if second {
                        w.finishIntro()
                        if p.phase != .recoveryRequired { p.setMode(awake:awake,display:screen) }
                        else { w.page = .awake }
                    } else { second = true }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(26).frame(width:480).interactiveDismissDisabled()
    }
}

struct ModesEditor: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var w: Workspace
    @State var draft = WorkMode(name:"",symbol:1,color:0,awake:true,display:false,fan:-1)
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text(tr("管理工作模式")).font(.title2.bold())
            if !w.options.modes.isEmpty {
                ScrollView {
                    ForEach(w.options.modes) { mode in
                        HStack {
                            Button { draft = mode } label: { Label(mode.name,systemImage:mode.icon).foregroundColor(mode.tint) }.buttonStyle(.plain)
                            Spacer()
                            Button { w.options.modes.removeAll { $0.id == mode.id } } label:{ Image(systemName:"trash") }
                        }
                    }
                }.frame(maxHeight:125)
            }
            TextField(tr("模式名称"),text:$draft.name).textFieldStyle(.roundedBorder)
            HStack {
                ForEach(WorkMode.symbols.indices,id:\.self) { i in
                    Button { draft.symbol = i } label: { Image(systemName:WorkMode.symbols[i]).frame(width:25).foregroundColor(i == draft.symbol ? draft.tint:.secondary) }
                }
            }
            HStack(spacing:22) {
                ForEach(WorkMode.colors.indices,id:\.self) { i in
                    Button { draft.color = i } label:{
                        Circle().fill(WorkMode.colors[i]).frame(width:28,height:28)
                            .overlay { if draft.color == i { Image(systemName:"checkmark").foregroundColor(.white) } }
                    }.buttonStyle(.plain)
                }
            }
            Toggle(tr("永不休眠"),isOn:$draft.awake)
            Toggle(tr("保持屏幕常亮"),isOn:$draft.display)
                .help(PowerSwitchCopy.lidConditions).accessibilityHint(PowerSwitchCopy.hint(screen:true))
            Picker(tr("风扇控制"),selection:$draft.fan) {
                ForEach(WorkMode.fans.indices,id:\.self) { i in Text(tr(WorkMode.fans[i])).tag(i-1) }
            }
            HStack {
                Button(tr("关闭")) { dismiss() }
                Spacer()
                Button(tr("保存")) {
                    if let i = w.options.modes.firstIndex(where:{$0.id == draft.id}) { w.options.modes[i] = draft }
                    else { w.options.modes.append(draft) }
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(draft.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || draft.name.count>48 || w.options.modes.count >= 100)
            }
        }.frame(width:450).padding(24)
    }
}

struct PreferencesPage: View {
    @EnvironmentObject var w: Workspace
    @EnvironmentObject var c: CoolingController
    @EnvironmentObject var p: PowerController
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var pending: Configuration?
    #if SHARED_CONTROL
    @ObservedObject private var control = SharedControl.shared
    private var mayRemove:Bool {
        !control.isWaiting && p.canUninstallHelper && c.mode == .automatic && !c.busy && !c.canReturn && !c.needsRecovery
    }
    private var permissionCard: some View {
        block("后台授权") {
            Label(tr(control.state.key),systemImage:control.state == .enabled ? "checkmark.shield.fill":"lock.shield")
                .font(.body.weight(.medium))
                .foregroundColor(control.state == .enabled ? .accentColor:.primary)
                .fixedSize(horizontal:false,vertical:true)
            Text(tr("授权由 macOS 管理。应用不会读取或保存管理员密码。"))
                .font(.callout).foregroundColor(.secondary)
            if let failure = control.failure {
                Text(tr("操作未完成") + " · " + failure).font(.callout).foregroundColor(.orange)
            }
            HStack(spacing:12) {
                if control.state == .unregistered {
                    Button(tr("首次授权")) { control.request() }.buttonStyle(.borderedProminent)
                }
                if control.state.installed {
                    if control.state == .needsApproval {
                        Button(tr("前往后台 App 活动")) { control.openSettings() }.buttonStyle(.borderedProminent)
                    } else {
                        Button(tr("管理后台授权")) { control.openSettings() }
                    }
                    Button(tr("移除辅助程序")) { removingPower = true }.disabled(!mayRemove)
                }
            }
            if control.state.installed && !mayRemove && !control.isWaiting {
                Text(tr("请先关闭永不休眠，并将风扇设为系统自动。"))
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .onAppear { control.refresh() }
        .onReceive(Timer.publish(every:3,on:.main,in:.common).autoconnect()) { _ in control.refresh() }
    }
    #else
    @State private var removal = false
    #endif
    @State private var removingPower = false
    @ViewBuilder func block<Content:View>(_ name:String, @ViewBuilder _ content:()->Content) -> some View {
        VStack(alignment:.leading,spacing:15) {
            Text(tr(name)).font(.system(size:16,weight:.semibold))
            Divider()
            content()
        }.toggleStyle(.switch).padding(20).frame(maxWidth:.infinity,alignment:.leading).surface()
    }
    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                #if SHARED_CONTROL
                permissionCard
                #endif
                block("外观") {
                    Picker(tr("界面语言"),selection:$w.options.language) {
                        Text(tr("跟随系统")).tag(0)
                        ForEach(Language.names.indices,id:\.self) { i in Text(Language.names[i]).tag(i+1) }
                    }.fixedSize()
                    Picker(tr("外观"),selection:$w.options.appearance) {
                        Text(tr("跟随系统")).tag(0)
                        Text(tr("日间模式")).tag(1)
                        Text(tr("夜间模式")).tag(2)
                    }.pickerStyle(.segmented).fixedSize()
                    HStack(spacing:24) {
                        Toggle(tr("显示小熊猫"),isOn:$w.options.panda)
                        Toggle(tr("动效"),isOn:$w.options.motion)
                        Toggle(tr("气泡"),isOn:$w.options.bubbles)
                    }.fixedSize()
                }
                block("启动与菜单栏") {
                    Toggle(tr("登录时启动"), isOn:Binding(get:{login},set:configureLogin))
                    Toggle(tr("启动后开启常驻"),isOn:$w.options.autoAwake).disabled(!p.canAutoStart && !w.options.autoAwake)
                    #if !SHARED_CONTROL
                    if !p.canAutoStart { Text(p.helperStatus).font(.caption).foregroundColor(.secondary) }
                    #endif
                    Toggle(tr("启动后应用上次风扇配置"),isOn:$w.options.autoFan).disabled(!c.supportsAutomaticRestore && !w.options.autoFan)
                    Toggle(tr("显示 Dock 图标"),isOn:$w.options.dock)
                    Picker(tr("菜单栏"),selection:$w.options.menu) {
                        ForEach(0..<5,id:\.self) { i in Text(tr(["仅图标","温度","转速","温度和转速","本次运行"][i])).tag(i) }
                    }.fixedSize()
                }
                block("悬浮窗") {
                    Toggle(tr("显示悬浮窗"),isOn:$w.options.floating)
                    HStack(spacing:22) {
                        Toggle(tr("置顶"),isOn:$w.options.pinned)
                        Toggle(tr("锁定位置"),isOn:$w.options.locked)
                        Toggle(tr("紧凑显示"),isOn:$w.options.compact)
                    }.fixedSize()
                }
                block("快捷键") {
                    Toggle(tr("启用全局快捷键"),isOn:$w.options.shortcuts)
                    if w.options.shortcuts {
                        ForEach(KeyBinding.actions.indices,id:\.self) { index in
                            HStack {
                                Toggle(tr(KeyBinding.actions[index]),isOn:$w.options.keys[index].enabled).fixedSize()
                                Spacer()
                                if w.conflicts.contains(index) { Text(tr("快捷键冲突")).foregroundColor(.orange) }
                                Picker("",selection:$w.options.keys[index].modifiers) {
                                    ForEach(KeyBinding.groups.indices,id:\.self) { i in Text(KeyBinding.groups[i]).tag(i) }
                                }.frame(width:112)
                                Picker("",selection:$w.options.keys[index].key) {
                                    ForEach(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init),id:\.self) { Text($0).tag($0) }
                                }.frame(width:80)
                            }
                        }
                    }
                }
                block("软件更新") { UpdateSection(updates:w.updates) }
                block("配置与权限") {
                    HStack {
                        Button(tr("导出配置")) { exportSettings() }
                        Button(tr("导入配置")) { importSettings() }.disabled(p.isEnabled || p.isBusy || c.mode != .automatic)
                        #if !SHARED_CONTROL
                        Button(tr("移除风扇辅助程序")) { removal = true }.disabled(c.mode != .automatic)
                        #endif
                    }
                    #if !SHARED_CONTROL
                    Text(tr("开启常驻时，macOS 会请求管理员授权。")).foregroundColor(.secondary)
                    Text(p.helperStatus).font(.callout).foregroundColor(.secondary)
                    HStack {
                        Button(tr("管理后台授权")) { SMAppService.openSystemSettingsLoginItems() }
                        Button(tr("移除电源辅助程序")) { removingPower = true }.disabled(!p.canUninstallHelper)
                    }
                    Text(c.status).foregroundColor(.secondary)
                    #endif
                    Text("Keep Working  2.0.0 Beta 10   ·   \(tr("本地测试版"))").font(.callout).foregroundColor(.secondary)
                }
            }.padding(3).padding(.bottom,24)
        }
        .confirmationDialog(tr("用导入的配置替换本机配置？"),isPresented:Binding(get:{pending != nil},set:{if !$0 { pending = nil }}),titleVisibility:.visible,presenting:pending) { config in
            Button(tr("导入配置")) {
                var next = config.settings
                next.shortcuts = false
                next.autoAwake = false
                next.autoFan = false
                next.floating = false
                guard !p.isEnabled, !p.isBusy, c.mode == .automatic, c.replaceProfiles(config.profiles) else { w.alert = tr("配置无效"); return }
                w.options = next
                p.lowBatteryThreshold = config.threshold
            }
        } message: { _ in Text(tr("导入后，自动执行和全局快捷键默认关闭。")) }
        #if SHARED_CONTROL
        .confirmationDialog(tr("移除辅助程序"),isPresented:$removingPower,titleVisibility:.visible) {
            Button(tr("移除辅助程序"),role:.destructive) {
                guard mayRemove else { w.alert = tr("操作未完成"); return }
                p.uninstallHelper { ok in
                    if ok { w.options.autoAwake = false; w.options.autoFan = false }
                    w.alert = tr(ok ? "已移除辅助程序":"无法移除辅助程序")
                }
            }
        } message: { Text(tr("移除后，下次使用永不休眠或风扇调速需重新授权。")) }
        #else
        .confirmationDialog(tr("移除电源辅助程序"),isPresented:$removingPower,titleVisibility:.visible) {
            Button(tr("移除电源辅助程序"),role:.destructive) { p.uninstallHelper { ok in w.alert = tr(ok ? "完成":"操作未完成") } }
        }
        .confirmationDialog(tr("移除风扇辅助程序"),isPresented:$removal,titleVisibility:.visible) {
            Button(tr("移除风扇辅助程序"),role:.destructive) { c.uninstallHelper { ok in w.alert = tr(ok ? "完成":"操作未完成") } }
        }
        #endif
    }
    func configureLogin(_ active:Bool) {
        do {
            if active { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { w.alert = error.localizedDescription }
        login = SMAppService.mainApp.status == .enabled
    }
    func exportSettings() {
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = "KeepWorking.json"
        dialog.allowedContentTypes = [.json]
        if dialog.runModal() == .OK, let url = dialog.url {
            var clean = w.options
            clean.recents = []
            let value = Configuration(settings:clean,threshold:p.lowBatteryThreshold,profiles:c.saved)
            do { try JSONEncoder().encode(value).write(to:url,options:.atomic) }
            catch { w.alert = error.localizedDescription }
        }
    }
    func importSettings() {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.json]
        if dialog.runModal() == .OK, let url = dialog.url {
            guard let attributes = try? url.resourceValues(forKeys:[.fileSizeKey]), let size = attributes.fileSize, size <= 8_000_000,
                  let data = try? Data(contentsOf:url), let config = try? JSONDecoder().decode(Configuration.self,from:data),
                  config.version == 2, config.settings.valid, (1...100).contains(config.threshold),
                  config.profiles.count <= 128, config.profiles.allSatisfy({c.validated($0) != nil}) else {
                w.alert = tr("配置无效"); return
            }
            pending = config
        }
    }
}
