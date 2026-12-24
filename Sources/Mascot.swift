import SwiftUI

struct PandaScene: View {
    let reading: MascotReading
    let animate: Bool
    let working: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var active: Bool { animate && !reduced }
    var body: some View {
        ZStack {
            Image(nsImage:Artwork.panda).resizable()
            PandaLayers(reading:reading,animate:active,working:working)
                .allowsHitTesting(false).accessibilityHidden(true)
        }.aspectRatio(1.5,contentMode:.fit)
    }

    // Deterministic rendering used for pose and motion reference tests.
    func art(time:Double, angle:Double) -> some View {
        PandaDrawing(reading:reading,active:animate,working:working).art(time:time,angle:angle)
    }
}

struct PandaDrawing {
    let reading:MascotReading
    let active:Bool
    let working:Bool
    var speed: Double { active ? reading.revolutions : 0 }
    func art(time t:Double, angle:Double) -> some View {
        Canvas { ctx,size in
            ctx.scaleBy(x:size.width/800,y:size.height/533.333333)
            ctx.draw(Image(nsImage:Artwork.panda),in:CGRect(x:0,y:0,width:800,height:533.333333))
            drawFan(ctx,angle:angle)
            if active && speed > 0 { drawWind(ctx,phase:angle) }
            if active { PandaExpression(time:t,working:working).draw(in:ctx) }
            if reading.drops>0 { drawSweat(ctx,time:active ? t:nil) }
        }
    }

    // The fan guard is fixed in the plane of the illustration. The motor,
    // swept blades and shadows are drawn under the guard in their own plane.
    func drawFan(_ context: GraphicsContext, angle:Double) {
        var base = context
        base.translateBy(x:631,y:311)
        base.rotate(by:.radians(0.252))
        base.scaleBy(x:0.655,y:1)
        let disc = Path(ellipseIn:CGRect(x:-94,y:-94,width:188,height:188))
        base.fill(disc,with:.radialGradient(Gradient(colors:[Color(kw:0x495949),Color(kw:0x64674e),Color(kw:0x444636)]),center:CGPoint(x:14,y:-10),startRadius:14,endRadius:105))
        base.stroke(disc,with:.color(Color(kw:0xffebca)),lineWidth:3)
        var rotor = base
        rotor.clip(to:disc)
        rotor.rotate(by:.radians(angle))
        var blade = Path()
        blade.move(to:CGPoint(x:-13,y:-1))
        blade.addCurve(to:CGPoint(x:3,y:-85),control1:CGPoint(x:-26,y:-43),control2:CGPoint(x:-19,y:-78))
        blade.addCurve(to:CGPoint(x:62,y:-55),control1:CGPoint(x:26,y:-94),control2:CGPoint(x:61,y:-69))
        blade.addCurve(to:CGPoint(x:17,y:0),control1:CGPoint(x:66,y:-31),control2:CGPoint(x:24,y:-34))
        blade.closeSubpath()
        for _ in 0..<3 {
            var shadow = rotor
            shadow.translateBy(x:5,y:5)
            shadow.fill(blade,with:.color(.black.opacity(0.24)))
            rotor.fill(blade,with:.linearGradient(Gradient(colors:[Color(kw:0xaba383),Color(kw:0xffeaca),Color(kw:0xd8c8a8)]),startPoint:CGPoint(x:0,y:0),endPoint:CGPoint(x:20,y:-83)))
            rotor.stroke(blade,with:.color(Color(kw:0xefe5c7)),lineWidth:1.2)
            rotor.rotate(by:.radians(2*Double.pi/3))
        }
        let hub = CGPoint(x:-29,y:3)
        for n in 0..<16 {
            let a = Double(n)*Double.pi/8
            var wire = Path()
            wire.move(to:hub)
            wire.addQuadCurve(to:CGPoint(x:95*cos(a),y:95*sin(a)),control:CGPoint(x:67*cos(a)-31,y:67*sin(a)+2))
            base.stroke(wire,with:.color(Color(kw:0x493f2b).opacity(0.48)),lineWidth:5)
            base.stroke(wire,with:.color(Color(kw:0xffedcc).opacity(0.96)),lineWidth:2.5)
        }
        let cap = Path(ellipseIn:CGRect(x:-54,y:-21,width:51,height:49))
        base.fill(cap,with:.linearGradient(Gradient(colors:[Color(kw:0xfffbe5),Color(kw:0xf9d5a4),Color(kw:0xd5ae7b)]),startPoint:CGPoint(x:-38,y:-18),endPoint:CGPoint(x:-9,y:22)))
        base.stroke(cap,with:.color(Color(kw:0x83654b)),lineWidth:2)
        base.fill(Path(ellipseIn:CGRect(x:-48,y:-13,width:20,height:10)),with:.color(.white.opacity(0.83)))
    }

    func drawWind(_ context:GraphicsContext,phase:Double) {
        var ctx = context
        let strength = min(1,speed/1.6)
        ctx.opacity = 0.17 + strength*0.38
        for n in 0..<3 {
            let y = Double(243+n*26)
            var air = Path()
            air.move(to:CGPoint(x:551,y:y))
            air.addCurve(to:CGPoint(x:452-60*strength,y:y-30),control1:CGPoint(x:513,y:y+35),control2:CGPoint(x:486,y:y-11))
            ctx.stroke(air,with:.color(Color(kw:0xf4fffa)),style:StrokeStyle(lineWidth:3.5,lineCap:.round,dash:[52,32],dashPhase:-phase*84/(2*Double.pi)))
        }
    }

    static let sites: [(Double,Double,Double)] = [(440,157,1.05),(392,122,0.78),(261,151,0.76),(462,184,0.73),(348,112,0.66)]
    func drawSweat(_ context:GraphicsContext,time:Double?) {
        let warmth = reading.warmth
        for (i,site) in Self.sites.prefix(reading.drops).enumerated() {
            var ctx = context
            let progress = time.map { ($0/(3.9-1.8*warmth)+Double(i)*0.38).truncatingRemainder(dividingBy:1) } ?? 0.48
            let fall = max(0,progress-0.33)
            let scale = site.2*(0.84+warmth*0.24)*min(1,0.53+progress*2)
            ctx.opacity = min(1,progress*7,max(0,(1-progress)*7))
            ctx.translateBy(x:site.0+(i==2 ? -1:1)*fall*14, y:site.1+fall*fall*72)
            ctx.rotate(by:.degrees(i==2 ? 14:-16))
            ctx.scaleBy(x:scale,y:scale)
            Self.drawDrop(ctx)
        }
    }

    static func drawDrop(_ ctx:GraphicsContext) {
        var drop = Path()
        drop.move(to:CGPoint(x:0,y:-13))
        drop.addCurve(to:CGPoint(x:0,y:15),control1:CGPoint(x:4,y:-6),control2:CGPoint(x:19,y:13))
        drop.addCurve(to:CGPoint(x:0,y:-13),control1:CGPoint(x:-18,y:15),control2:CGPoint(x:-6,y:-5))
        ctx.stroke(drop,with:.color(Color(kw:0x554533).opacity(0.5)),lineWidth:4)
        ctx.fill(drop,with:.linearGradient(Gradient(colors:[.white,Color(kw:0xa4f3ff),Color(kw:0x56b7ec)]),startPoint:CGPoint(x:0,y:-10),endPoint:CGPoint(x:0,y:14)))
        ctx.stroke(drop,with:.color(.white),lineWidth:1.8)
        ctx.fill(Path(ellipseIn:CGRect(x:-5,y:-1,width:4.7,height:8)),with:.color(.white))
    }

}

extension CoolingController {
    var mascot: MascotReading { MascotReading(speeds:speeds,cpu:cpuTemperature,gpu:gpuTemperature) }
}
