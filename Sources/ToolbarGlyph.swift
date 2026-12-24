import SwiftUI

/// A simple face sized to sit beside a medium 17 pt SF Symbol.
/// All segments inherit the toolbar tint, including at increased contrast.
private struct RedPandaOutline: Shape {
    let hidden: Bool

    func path(in rect: CGRect) -> Path {
        // Construct one side on a 24-unit grid, then reflect it about the nose.
        var side = Path()
        side.move(to: .init(x: 12, y: 5.8))
        side.addCurve(to: .init(x: 2.95, y: 12.25),
                      control1: .init(x: 6.35, y: 5.8), control2: .init(x: 3.65, y: 9.15))
        side.addQuadCurve(to: .init(x: 1.95, y: 14.4), control: .init(x: 2.55, y: 13.75))
        side.addCurve(to: .init(x: 12, y: 20.6),
                      control1: .init(x: 3.05, y: 17.7), control2: .init(x: 7.35, y: 20.6))

        side.move(to: .init(x: 8.45, y: 6.45))
        side.addCurve(to: .init(x: 2.95, y: 3.75),
                      control1: .init(x: 7.1, y: 4.35), control2: .init(x: 4.2, y: 2.6))
        side.addCurve(to: .init(x: 4, y: 9.5),
                      control1: .init(x: 1.85, y: 4.85), control2: .init(x: 2.65, y: 8.25))

        if hidden {
            side.move(to: .init(x: 6.45, y: 11.4))
            side.addQuadCurve(to: .init(x: 9.35, y: 11.4), control: .init(x: 7.9, y: 13.45))
        } else {
            side.move(to: .init(x: 7.9, y: 11.1))
            side.addLine(to: .init(x: 7.9, y: 12.4))
        }

        var face = side
        face.addPath(side, transform: .init(a: -1, b: 0, c: 0, d: 1, tx: 24, ty: 0))
        face.move(to: .init(x: 10.4, y: 14.4))
        face.addQuadCurve(to: .init(x: 13.6, y: 14.4), control: .init(x: 12, y: 16.15))
        let scale = min(rect.width, rect.height) / 24
        return face.applying(.init(a: scale, b: 0, c: 0, d: scale,
                                   tx: rect.midX - 12 * scale, ty: rect.midY - 12 * scale))
    }
}

struct PandaGlyph: View {
    let hidden: Bool
    var diameter: CGFloat = 21

    var body: some View {
        RedPandaOutline(hidden: hidden)
            .stroke(style: StrokeStyle(lineWidth: diameter / 14.4, lineCap: .round, lineJoin: .round))
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
    }
}

struct ToolbarButtons: View {
    let pandaVisible: Bool
    let toggleAppearance: () -> Void
    let togglePanda: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.interfaceMotion) private var motion

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 12) {
            HeaderControl(name: tr(dark ? "日间模式" : "夜间模式"), action: toggleAppearance) {
                ZStack {
                    Image(systemName: dark ? "sun.max" : "moon.stars")
                        .font(.system(size: 17, weight: .medium))
                        .id(dark).transition(motion ? .scale(scale: 0.56).combined(with: .opacity) : .identity)
                }
                .rotationEffect(.degrees(motion && dark ? 90 : 0))
                .animation(motion ? InteractionMotion.travel : nil, value: dark)
            }
            HeaderControl(name: tr(pandaVisible ? "隐藏小熊猫" : "显示小熊猫"), action: togglePanda) {
                ZStack {
                    PandaGlyph(hidden: !pandaVisible)
                        .id(pandaVisible).transition(motion ? .opacity.combined(with: .scale(scale: 0.87)) : .identity)
                }
                .animation(motion ? InteractionMotion.touch : nil, value: pandaVisible)
            }
        }
        .foregroundStyle(dark ? Color.yellow : Color.indigo)
    }
}

struct HeaderControl<Icon:View>: View {
    let name: String
    let action: ()->Void
    @ViewBuilder var icon: ()->Icon
    @Environment(\.colorScheme) var scheme
    @Environment(\.interfaceMotion) private var motion
    @State private var hover = false
    var body: some View {
        Button(action:action) {
            icon().frame(width:38,height:38).contentShape(Circle())
        }.buttonStyle(PressFeedback(scale:0.89))
            .background {
                if #available(macOS 26.0,*) { Color.clear.glassEffect(.regular.interactive(),in:Circle()) }
            }
            .background(scheme == .dark ? Color(kw:0x28404b):Color.white,in:Circle())
            .overlay(Circle().stroke(.secondary.opacity(hover ? 0.35:0.12)))
            .shadow(color:.black.opacity(0.05),radius:2,y:2)
            .scaleEffect(motion && hover ? 1.055:1)
            .animation(motion ? InteractionMotion.touch:nil,value:hover)
            .onHover { hover = $0 }.accessibilityLabel(name).help(name)
    }
}
