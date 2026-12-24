import SwiftUI

/// The painted pose, cup, both sleeves and paws are immutable. Only draw
/// small details inside the original lenses and above the rim of the cup.
struct PandaExpression {
    let time: Double
    let working: Bool

    private func ease(_ x: Double) -> Double {
        let v = min(1, max(0, x))
        return v * v * (3 - 2 * v)
    }

    static func beats(working:Bool) -> [Double] {
        working ? [3.4,9.7,17.8] : [2.2,8.3,13.1,20.5]
    }
    private var blink: Double {
        let t = time.truncatingRemainder(dividingBy: 23)
        for beat in Self.beats(working:working) {
            let dt = t - beat
            if (0...0.235).contains(dt) {
                return ease(dt / 0.085) * ease((0.235 - dt) / 0.13)
            }
        }
        return 0
    }

    func draw(in context: GraphicsContext) {
        steam(in: context)
        let closed = blink
        if closed > 0 {
            eyelid(context, x: 290, y: 210, rx: 19.6, ry: 22.4, closure: closed)
            eyelid(context, x: 377, y: 205, rx: 27.5, ry: 23, closure: closed)
        }
    }

    private func eyelid(_ context: GraphicsContext, x: Double, y: Double,
                        rx: Double, ry: Double, closure: Double) {
        var ctx = context
        ctx.translateBy(x: x, y: y)
        // A curved lid comes down over the original eye. Neither the iris
        // nor the frame moves. The arc eases into a relaxed expression.
        let lens = Path(ellipseIn: CGRect(x: -rx, y: -ry, width: rx*2, height: ry*2))
        ctx.clip(to: lens)
        let line = -ry + closure * (ry + 2)
        let end = line - 3
        var edge = Path()
        edge.move(to: CGPoint(x: -rx, y: end))
        edge.addQuadCurve(to: CGPoint(x: rx, y: end-2), control: CGPoint(x: 0, y: line+11))
        var upper = edge
        upper.addLine(to: CGPoint(x: rx, y: -ry-8))
        upper.addLine(to: CGPoint(x: -rx, y: -ry-8))
        upper.closeSubpath()
        var lower = Path()
        let lift = ry * (1-closure)
        lower.move(to: CGPoint(x: -rx, y: lift+end+ry*(1-closure)-2))
        lower.addQuadCurve(to: CGPoint(x: rx, y: lift+end+ry*(1-closure)-4),
                           control: CGPoint(x: 0, y: lift+line+ry*(1-closure)+9))
        lower.addLine(to: CGPoint(x: rx, y: ry+4))
        lower.addLine(to: CGPoint(x: -rx, y: ry+4))
        lower.closeSubpath()
        let skin = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [Color(kw:0xe6ae8c), Color(kw:0xffe2c8), Color(kw:0xffecdb)]),
            startPoint: CGPoint(x: 0,y: -ry), endPoint: CGPoint(x: 0,y: ry))
        ctx.opacity = ease(closure*4)
        ctx.fill(upper, with: skin)
        ctx.fill(lower, with: skin)
        ctx.stroke(edge, with: .color(Color(kw:0x754633)), style: StrokeStyle(lineWidth:3.6, lineCap:.round))
    }

    private func steam(in context: GraphicsContext) {
        // Short wisps fade before recycling, with no motion near the hands.
        for i in 0...1 {
            let t = (time / 3.9 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
            var p = Path()
            let x = 49.0 + Double(i)*11
            let y = 383 - t*30
            p.move(to: CGPoint(x:x,y:y))
            p.addCurve(to: CGPoint(x:x-4+5*sin(t*5),y:y-28),
                       control1: CGPoint(x:x+10,y:y-8),control2: CGPoint(x:x-12,y:y-18))
            let opacity = sin(t * .pi) * (working ? 0.35 : 0.55)
            context.stroke(p, with:.color(.white.opacity(opacity)),style: StrokeStyle(lineWidth:3.4,lineCap:.round))
        }
    }
}
