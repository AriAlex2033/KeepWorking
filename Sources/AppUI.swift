import AppKit
import SwiftUI

extension Color {
    init(kw hex: Int) {
        self.init(.sRGB, red:Double(hex>>16 & 255)/255,green:Double(hex>>8 & 255)/255,blue:Double(hex & 255)/255)
    }
}
private struct Surface: ViewModifier {
    @Environment(\.colorScheme) var scheme
    var radius: CGFloat
    func body(content:Content) -> some View {
        let shape = RoundedRectangle(cornerRadius:radius, style:.continuous)
        content.background(scheme == .dark ? Color(kw:0x20323f) : Color.white,in:shape)
            .overlay(shape.stroke(Color.secondary.opacity(0.15)))
            .shadow(color:.black.opacity(0.035),radius:2,y:2)
    }
}
extension View {
    func surface(_ radius:CGFloat = 20) -> some View { modifier(Surface(radius:radius)) }
    @ViewBuilder func glassPanel() -> some View {
        if #available(macOS 26.0, *) { self.background { Color.clear.glassEffect(.regular, in: RoundedRectangle(cornerRadius:23, style:.continuous)) }.background(Color(nsColor:.controlBackgroundColor).opacity(0.72),in:RoundedRectangle(cornerRadius:23,style:.continuous)).overlay(RoundedRectangle(cornerRadius:23,style:.continuous).stroke(.white.opacity(0.36))) }
        else { self.background(.regularMaterial,in:RoundedRectangle(cornerRadius:23,style:.continuous)) }
    }
}

enum Artwork {
    static func load(_ name:String, _ ext:String) -> NSImage {
        Bundle.main.url(forResource:name,withExtension:ext).flatMap { NSImage(contentsOf:$0) } ?? NSImage(size:.zero)
    }
    static let icon = load("AppIcon","icns")
    static let panda = load("Ari","png")
}

struct MainView: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Shell().id(workspace.options.language)
            .sheet(isPresented:$workspace.onboarding) { IntroView() }
            .alert(appName(),isPresented:Binding(get:{workspace.alert != nil},set:{ if !$0 { workspace.alert = nil } })) {
                Button(tr("好")) { workspace.alert = nil }
            } message: { Text(workspace.alert ?? "") }
            .environmentObject(workspace).environmentObject(workspace.power).environmentObject(workspace.cooling)
            .environmentObject(workspace.power.log).tint(Color(kw:0x10a778))
            .environment(\.locale,Locale(identifier:Language.codes[Language.resolve(workspace.options.language)]))
            .environment(\.interfaceMotion,InteractionMotion.available(workspace.options.motion,reduced:reduced,visible:workspace.visible && workspace.foreground))
            .preferredColorScheme(workspace.scheme)
    }
}

private struct Shell: View {
    @EnvironmentObject var w: Workspace
    @EnvironmentObject var p: PowerController
    @EnvironmentObject var fan: CoolingController
    @Environment(\.colorScheme) var scheme
    @Environment(\.interfaceMotion) private var motion
    @State var editModes = false
    var dark: Bool { scheme == .dark }
    var body: some View {
        HStack(spacing:0) {
            sidebar.frame(width:230)
            VStack(alignment:.leading,spacing:0) {
                toolbar.frame(height:80)
                ZStack(alignment:.topLeading) {
                    pageBody
                        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                        .id(w.page)
                        .transition(InteractionMotion.pageTransition(direction:w.navigationDirection,enabled:motion))
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                .clipped()
                .animation(motion ? InteractionMotion.reveal:nil,value:w.page)
                #if SHARED_CONTROL
                .overlay(alignment:.bottom) { ApprovalNotice().padding(.bottom,15) }
                #endif
            }.padding(.horizontal,29)
        }
        .background(dark ? Color(kw:0x14222d) : Color(kw:0xf6f9fb))
        .foregroundColor(dark ? Color(kw:0xeff8ff) : Color(kw:0x172f39))
        .ignoresSafeArea()
        .sheet(isPresented:$editModes) { ModesEditor() }
    }
    @ViewBuilder private var pageBody: some View {
        switch w.page {
        case .home: Overview()
        case .awake: PowerPage()
        case .fans: FanPage(cooling:fan)
        case .history: HistoryPage()
        case .prompts: PromptPage()
        case .settings: PreferencesPage()
        }
    }
    var sidebar: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:7) {
                Image(nsImage: Artwork.icon).resizable().frame(width:56,height:56)
                VStack(alignment:.leading,spacing:3) {
                    Text(appName()).font(.system(size:17, weight:.bold)).minimumScaleFactor(0.7).lineLimit(1)
                    Text(Language.resolve(w.options.language) < 2 ? "Keep Working!" : "2.0 Beta").font(.system(size:12,weight:.semibold)).foregroundColor(.secondary)
                }
            }.padding(.top,56).padding(.bottom,21)
            NavigationList(pages:Page.allCases.filter { $0 != .fans || fan.hasFans || w.page == .fans },
                           selected:w.page,attention:p.attention) { page in
                if w.page != page { w.page = page }
            }
            Spacer(minLength:15)
            VStack(alignment:.leading,spacing:14) {
                Divider()
                HStack {
                    Image(systemName:p.snapshot.batteryPercent == nil ? "desktopcomputer" : "laptopcomputer").font(.system(size:23))
                    VStack(alignment:.leading,spacing:2) {
                        Text(w.device).fontWeight(.semibold)
                        Text(w.chip).font(.caption).foregroundColor(.secondary)
                    }
                }
                HStack(spacing:6) {
                    Image(systemName:p.snapshot.onBattery ? "battery.75" : "battery.100.bolt").foregroundColor(.teal)
                    Text(p.powerText).font(.system(size:12)).lineLimit(2).minimumScaleFactor(0.8)
                }
            }.padding(.horizontal,10).padding(.bottom,16)
        }.padding(.horizontal,13)
        .background(Color.white.opacity(dark ? 0.035:0.34),in:RoundedRectangle(cornerRadius:23))
        .overlay(RoundedRectangle(cornerRadius:23).stroke(.white.opacity(dark ? 0.14:0.85)))
        .padding(10).background(LinearGradient(colors:dark ? [Color(kw:0x122d39),Color(kw:0x10353d)] : [Color(kw:0xe1f8f5),Color(kw:0xccf3f0),Color(kw:0xc9f6eb)],startPoint:.topTrailing,endPoint:.bottomLeading))
    }
    var toolbar: some View {
        HStack(spacing:12) {
            ZStack(alignment:.leading) {
                Text(w.page.name).font(.system(size:25,weight:.bold)).lineLimit(1).minimumScaleFactor(0.65)
                    .id(w.page)
                    // Keep only one readable heading, even on a quick reversal.
                    .transition(motion ? .asymmetric(
                        insertion:.opacity.combined(with:.offset(y:w.navigationDirection*6)),
                        removal:.identity.animation(nil)):.identity)
            }.animation(motion ? InteractionMotion.reveal:nil,value:w.page)
            Spacer(minLength:5)
            Menu {
                ForEach(w.modes) { mode in
                    Button { w.apply(mode) } label: { Label(tr(mode.name),systemImage:mode.icon) }.disabled(p.isBusy || p.phase == .recoveryRequired)
                }
                Divider()
                Button(tr("管理工作模式")) { editModes = true }
            } label: {
                Label(w.activeMode.map{tr($0.name)} ?? tr("自定义"),systemImage:w.activeMode?.icon ?? "slider.horizontal.3").lineLimit(1)
            }.menuStyle(.borderedButton).fixedSize().controlSize(.large)
            Divider().frame(height:18)
            ToolbarButtons(pandaVisible: w.options.panda,
                           toggleAppearance: { w.options.appearance = dark ? 1 : 2 },
                           togglePanda: { w.options.panda.toggle() })
        }.font(.system(size:13,weight:.medium)).controlSize(.large)
    }
}

struct PowerSwitches: View {
    @Environment(\.colorScheme) var scheme
    @EnvironmentObject var p: PowerController
    @EnvironmentObject var w: Workspace
    var body: some View {
        VStack(spacing:0) {
            row(false)
            Divider().padding(.leading,46)
            row(true)
        }.padding(.horizontal,18).padding(.vertical,2).glassPanel()
    }
    func row(_ screen:Bool) -> some View {
        let title = tr(screen ? "保持屏幕常亮" : "永不休眠")
        let subtitle = PowerSwitchCopy.subtitle(screen:screen)
        let color: Color = screen ? .orange : .indigo
        return HStack(spacing:12) {
            Image(systemName: screen ? "sun.max" : "moon.stars").font(.system(size:18))
                .foregroundColor(color).frame(width:34,height:34).background(color.opacity(0.13),in:Circle())
                .activationBounce(screen ? p.displayActive:p.isEnabled)
            VStack(alignment:.leading,spacing:3) {
                Text(title).font(.system(size:15,weight:.semibold))
                Text(subtitle).font(.system(size:12)).foregroundColor(scheme == .dark ? Color(kw:0xc6d7de) : Color(kw:0x506a74))
                    .fixedSize(horizontal:false,vertical:true)
            }.lineLimit(2)
            Spacer(minLength:2)
            Toggle(title,isOn:Binding(get:{ screen ? p.keepDisplayOn : p.isEnabled || p.phase == .starting },set:{ value in
                w.selectedMode = nil
                if screen { p.keepDisplayOn = value } else { p.toggle() }
            })).labelsHidden().toggleStyle(.switch).controlSize(.regular).tint(.green)
                .accessibilityHint(PowerSwitchCopy.hint(screen:screen))
                .disabled(p.isBusy || p.phase == .recoveryRequired)
        }.frame(minHeight:69)
            .help(screen ? PowerSwitchCopy.lidConditions : subtitle)
    }
}

struct VentilationNote: View {
    var body: some View {
        HStack(spacing:7) {
            Image(systemName:"exclamationmark.triangle").foregroundColor(.orange)
            Text(tr("合盖运行时，请注意保持通风。放入密闭背包可能导致电脑过热。")).font(.system(size:12)).foregroundColor(.secondary)
        }.fixedSize(horizontal:false,vertical:true)
    }
}

private struct PowerPage: View {
    @EnvironmentObject var p: PowerController
    @EnvironmentObject var w: Workspace
    func pair(_ label:String,_ value:String) -> some View {
        HStack(alignment:.firstTextBaseline) {
            Text(tr(label)).foregroundColor(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.padding(.vertical,3)
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack(spacing:26) {
                    PowerSwitches().frame(maxWidth:380)
                    VStack(alignment:.leading,spacing:10) {
                        Text(p.stateTitle).font(.title3.bold()).foregroundColor(p.attention ? .orange : .teal)
                        Text(tr(p.detail)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        if p.phase == .recoveryRequired { Button(tr("恢复系统设置")) { p.toggle() }.disabled(p.isBusy) }
                        if p.isBusy { ProgressView().controlSize(.small) }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.padding(22).surface()
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text(tr("实时状态")).font(.headline)
                        Spacer()
                        Button(tr("刷新")) { p.refresh() }
                    }
                    pair("系统禁睡",p.sleepDisabled.map{tr($0 ? "已开启":"已关闭")} ?? "—")
                    pair("亮屏请求",tr(p.displayActive ? "已开启":"已关闭"))
                    pair("机盖",tr(p.lidText))
                    pair("内屏",tr(p.panelStatus))
                    pair("合盖亮屏",p.closedDisplayStatus)
                    pair("外接显示器",p.panelSnapshot.map{String($0.externalCount)} ?? "—")
                    pair("网络",tr(p.networkText))
                    pair("供电",p.powerText)
                    Text(PowerSwitchCopy.lidConditions).font(.callout).foregroundColor(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                    Text(tr("背光未验证。内屏状态仅代表系统报告。")).font(.callout).foregroundColor(.secondary)
                }.padding(20).surface()
                VStack(alignment:.leading,spacing:13) {
                    HStack {
                        Text(tr("低电量停止常驻"))
                        Spacer()
                        Stepper("\(p.lowBatteryThreshold)%",value:$p.lowBatteryThreshold,in:1...100).fixedSize()
                    }
                    VentilationNote()
                }.padding(20).surface()
            }.padding(3).padding(.bottom,20)
        }
    }
}
