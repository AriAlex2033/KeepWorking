import SwiftUI

/// Motion follows the app preference, macOS Reduce Motion and window visibility.
/// Animate just the responding element, never the sensor or control model.
private struct InterfaceMotionKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var interfaceMotion: Bool {
        get { self[InterfaceMotionKey.self] }
        set { self[InterfaceMotionKey.self] = newValue }
    }
}

enum InteractionMotion {
    static func available(_ enabled:Bool, reduced:Bool, visible:Bool) -> Bool {
        enabled && !reduced && visible
    }
    private static func timing(_ animation:Animation) -> Animation {
        #if KW_MOTION_TEST
        // Renderers can sample a slower presentation after verifying real-time playback.
        if MotionProbe.renderRate != 1 { return animation.speed(MotionProbe.renderRate) }
        #endif
        return animation
    }
    static var travel:Animation { timing(.spring(response:0.315,dampingFraction:0.855,blendDuration:0.08)) }
    static var touch:Animation { timing(.spring(response:0.205,dampingFraction:0.79,blendDuration:0.04)) }
    static var reveal:Animation { timing(.timingCurve(0.22,0.82,0.24,1,duration:0.245)) }
    static var tint:Animation { timing(.easeInOut(duration:0.16)) }
    static func pageTransition(direction:CGFloat, enabled:Bool) -> AnyTransition {
        guard enabled else { return .identity }
        return .asymmetric(
            insertion: .opacity.combined(with:.offset(y:direction*13)).animation(reveal),
            removal: .opacity.animation(timing(.easeOut(duration:0.105))))
    }
}

struct PressFeedback: ButtonStyle {
    @Environment(\.interfaceMotion) private var motion
    var scale: CGFloat = 0.966
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.77:1)
            .scaleEffect(configuration.isPressed && motion ? scale:1)
            .animation(motion ? InteractionMotion.touch:nil,value:configuration.isPressed)
    }
}

private struct NavigationAnchors: PreferenceKey {
    static let defaultValue: [Page: Anchor<CGRect>] = [:]
    static func reduce(value:inout [Page: Anchor<CGRect>],nextValue:()->[Page: Anchor<CGRect>]) {
        value.merge(nextValue(),uniquingKeysWith:{ _,new in new })
    }
}

/// One continuous highlight behind the label layer. The anchors include the
/// separator and move with the actual layout if an unsupported page disappears.
private struct NavigationBand: View, Animatable {
    var center: CGFloat
    let frame: CGRect
    let dark: Bool
    var animatableData: CGFloat {
        get { center }
        set { center = newValue }
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius:15,style:.continuous)
        #if KW_MOTION_TEST
        let _ = MotionProbe.record(center)
        #endif
        return shape.fill(Color.white.opacity(dark ? 0.13:0.9))
            .overlay(shape.strokeBorder(Color.white.opacity(dark ? 0.10:0.72),lineWidth:0.75))
            .shadow(color:Color(kw:0x12664c).opacity(dark ? 0.025:0.065),radius:4,y:2)
            .frame(width:frame.width,height:frame.height)
            .position(x:frame.midX,y:center)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct NavigationList: View {
    let pages: [Page]
    let selected: Page
    let attention: Bool
    let select: (Page)->Void
    @Environment(\.interfaceMotion) private var motion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing:5) {
            ForEach(pages,id:\.rawValue) { page in
                if page == .settings { Divider().padding(.vertical,10).padding(.horizontal,10) }
                NavigationItem(page:page,selected:selected == page,
                               attention:page == .awake && attention,action:{ select(page) })
                    .anchorPreference(key:NavigationAnchors.self,value:.bounds) { [page:$0] }
            }
        }.backgroundPreferenceValue(NavigationAnchors.self) { anchors in
            GeometryReader { proxy in
                if let target = anchors[selected] {
                    let rect = proxy[target]
                    NavigationBand(center:rect.midY,frame:rect,dark:scheme == .dark)
                        .animation(motion ? InteractionMotion.travel:nil,value:rect.midY)
                }
            }.allowsHitTesting(false)
        }
    }
}

private struct NavigationItem: View {
    let page:Page
    let selected:Bool
    let attention:Bool
    let action:()->Void
    @Environment(\.interfaceMotion) private var motion
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    private var dark:Bool { scheme == .dark }
    var body: some View {
        Button(action:action) {
            HStack(spacing:13) {
                Image(systemName:page.icon)
                    .font(.system(size:16,weight:selected ? .semibold:.medium))
                    .frame(width:23)
                    .scaleEffect(selected ? 1.075:(hovering && motion ? 1.045:1))
                    .activationBounce(selected)
                Text(page.name).font(.system(size:14,weight:selected ? .semibold:.medium))
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer()
                if attention { Image(systemName:"exclamationmark.circle.fill").foregroundColor(.orange) }
            }
            .offset(x:motion && (hovering || selected) ? 2:0)
            .padding(.horizontal,13).frame(height:43).contentShape(Rectangle())
            .foregroundColor(selected ? (dark ? Color.mint:Color(kw:0x007959)) : (dark ? Color(kw:0xb8ced8):Color(kw:0x47616d)))
            .background(RoundedRectangle(cornerRadius:15,style:.continuous)
                .fill(Color.white.opacity(hovering && !selected ? (dark ? 0.06:0.50):0)))
            .animation(motion ? InteractionMotion.tint:nil,value:hovering)
            .animation(motion ? InteractionMotion.travel:nil,value:selected)
        }
        .buttonStyle(PressFeedback(scale:0.969))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected:[])
    }
}

private struct ActivationBounce: ViewModifier {
    @Environment(\.interfaceMotion) private var motion
    let active:Bool
    @State private var counter = 0
    @ViewBuilder func body(content:Content) -> some View {
        if #available(macOS 14, *) {
            content.symbolEffect(.bounce,options:.speed(1.42),value:counter)
                .onChange(of:active) { value in if motion && value { counter &+= 1 } }
        } else {
            content
        }
    }
}
extension View {
    func activationBounce(_ active:Bool) -> some View {
        modifier(ActivationBounce(active:active))
    }
    func changingReading(_ value:String, enabled:Bool = true) -> some View {
        modifier(ReadingTransition(value:value,enabled:enabled))
    }
}

private struct ReadingTransition: ViewModifier {
    @Environment(\.interfaceMotion) private var motion
    let value:String
    let enabled:Bool
    @ViewBuilder func body(content:Content) -> some View {
        if #available(macOS 14, *) {
            content.contentTransition(motion && enabled ? .numericText():.identity)
                .animation(motion && enabled ? .easeOut(duration:0.215):nil,value:value)
        } else { content }
    }
}

#if SHARED_CONTROL
struct ApprovalNotice: View {
    @ObservedObject private var service = SharedControl.shared
    @Environment(\.interfaceMotion) private var motion
    var body: some View {
        ZStack {
            if service.isWaiting {
                HStack(spacing:12) {
                    Image(systemName:"lock.shield").font(.title2).foregroundColor(.teal)
                    VStack(alignment:.leading,spacing:4) {
                        Text(tr(service.state.key)).font(.system(size:13,weight:.semibold))
                        Text(tr("90 秒内确认，刚才的操作会自动继续。")).font(.caption).foregroundColor(.secondary)
                    }.fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:2)
                    Button(tr("取消")) { service.cancelAll() }
                    Button(tr("管理后台授权")) { service.openSettings() }.buttonStyle(.borderedProminent)
                }
                .padding(.horizontal,18).padding(.vertical,13)
                .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:18,style:.continuous).stroke(.teal.opacity(0.23)))
                .shadow(color:.black.opacity(0.11),radius:9,y:4)
                .transition(motion ? .opacity.combined(with:.offset(y:10)):.identity)
            }
        }.animation(motion ? InteractionMotion.reveal:nil,value:service.isWaiting)
    }
}
#endif
