import AppKit
import QuartzCore
import SwiftUI

/// The painting stays in one fixed Image. All movement is in small layers
/// above it. There is no timer or per-frame invalidation of the window.
struct PandaLayers: NSViewRepresentable {
    let reading:MascotReading
    let animate:Bool
    let working:Bool
    func makeNSView(context:Context) -> PandaLayerView { PandaLayerView(frame:.zero) }
    func updateNSView(_ view:PandaLayerView,context:Context) {
        view.update(reading,active:animate,working:working)
    }
    static func dismantleNSView(_ view:PandaLayerView,coordinator:()) { view.stop() }
}

@MainActor private enum PandaSprites {
    static let wheelRect = CGRect(x:559,y:208,width:144,height:206)
    static let steamRect = CGRect(x:23,y:317,width:63,height:68)
    static let eyesRect = CGRect(x:265,y:177,width:146,height:60)
    static let drawing=PandaDrawing(reading:.init(speeds:[1500],cpu:nil,gpu:nil),active:true,working:false)

    /// Draw at the original illustration's coordinates. Only the selected
    /// patch is allocated. All windows share the same immutable images.
    static func patch(_ rect:CGRect, draw:@escaping (GraphicsContext)->Void) -> CGImage? {
        let image = Canvas { context,_ in
            context.translateBy(x:-rect.minX,y:-rect.minY)
            draw(context)
        }.frame(width:rect.width,height:rect.height)
        return ImageRenderer(content:image).cgImage
    }

    // Each of the three identical blades travels 120 degrees per cycle.
    static let wheel = (0..<24).compactMap { index in
        patch(wheelRect) { drawing.drawFan($0,angle:Double(index)*2*Double.pi/72) }
    }
    static let steam = (0..<48).compactMap { index in
        patch(steamRect) { PandaExpression(time:3.9*Double(index)/48,working:false).draw(in:$0) }
    }
    static let eyelids = (0...12).compactMap { index in
        patch(eyesRect) { PandaExpression(time:2.2+Double(index)*0.235/12,working:false).draw(in:$0) }
    }
    static let drop = patch(CGRect(x:-18,y:-18,width:36,height:36)) { PandaDrawing.drawDrop($0) }
}

final class PandaLayerView:NSView {
    private static let height=800.0/1.5
    let stage=CALayer(), wheel=CALayer(), eyes=CALayer(), steam=CALayer()
    let wind=CAShapeLayer()
    let drops=PandaDrawing.sites.map { _ in CALayer() }
    private var reading:MascotReading?
    private var active=false, working=false
    private var phase=RotorPhase(), drip=RotorPhase()
    private var running=false, previousWork:Bool?
    private var previousHeat:Double?
    private var previousDrops:Int?
    private var now:Double { CACurrentMediaTime() }

    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer=true
        setAccessibilityElement(false)
        layer?.addSublayer(stage)
        stage.bounds=CGRect(x:0,y:0,width:800,height:Self.height)
        func place(_ item:CALayer,_ rect:CGRect) {
            item.bounds=CGRect(origin:.zero,size:rect.size)
            item.position=CGPoint(x:rect.midX,y:Self.height-rect.midY)
            stage.addSublayer(item)
        }
        place(wheel,PandaSprites.wheelRect)
        place(steam,PandaSprites.steamRect)
        place(eyes,PandaSprites.eyesRect)
        wind.frame=stage.bounds
        wind.strokeColor=NSColor(red:0.96,green:1,blue:0.98,alpha:1).cgColor
        wind.fillColor=nil
        wind.lineCap = .round
        wind.lineWidth=3.5
        wind.lineDashPattern=[52,32]
        stage.addSublayer(wind)
        for layer in drops {
            layer.bounds=CGRect(x:0,y:0,width:36,height:36)
            layer.contents=PandaSprites.drop
            stage.addSublayer(layer)
        }
    }
    required init?(coder:NSCoder) { nil }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale=min(bounds.width/800,bounds.height/Self.height)
        stage.position=CGPoint(x:bounds.midX,y:bounds.midY)
        stage.setAffineTransform(CGAffineTransform(scaleX:scale,y:scale))
        CATransaction.commit()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        render()
    }
    func update(_ sample:MascotReading,active:Bool,working:Bool) {
        guard self.reading != sample || self.active != active || self.working != working else {return}
        self.reading=sample
        self.active=active
        self.working=working
        render()
    }
    func stop() {
        active=false
        render()
    }
    private func render() {
        guard let reading else {return}
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let live=active && window != nil
        let speed=live ? reading.revolutions:0
        let t=now
        if speed != phase.speed || wheel.contents == nil {
            phase.change(to:speed,at:t)
            turn(at:speed)
        }
        if live != running || previousWork != working {
            face(live)
            previousWork=working
        }
        if live != running || previousHeat != reading.warmth || previousDrops != reading.drops {
            drip.change(to:live ? 1/(3.9-1.8*reading.warmth):0,at:t)
            sweat(reading,live:live)
            previousHeat=reading.warmth
            previousDrops=reading.drops
        }
        running=live
    }

    private func cycle(_ images:[CGImage],period:Double,offset:Double=0) -> CAKeyframeAnimation {
        let loop=CAKeyframeAnimation(keyPath:"contents")
        loop.calculationMode = .discrete
        loop.values=images
        loop.duration=period
        loop.timeOffset=period*offset
        loop.repeatCount = .infinity
        return loop
    }
    private func turn(at speed:Double) {
        wheel.removeAllAnimations()
        wind.removeAllAnimations()
        let images=PandaSprites.wheel
        guard !images.isEmpty else {return}
        let fraction=(phase.turns*3).truncatingRemainder(dividingBy:1)
        wheel.contents=images[min(images.count-1,Int(Double(images.count)*fraction))]
        wind.isHidden=speed==0
        guard speed>0 else {return}
        wheel.add(cycle(images,period:1/(3*speed),offset:fraction),forKey:"fan")
        let strength=min(1,speed/1.6)
        wind.opacity=Float(0.17+strength*0.38)
        let path=CGMutablePath()
        for i in 0..<3 {
            let y=Self.height-Double(243+i*26)
            path.move(to:CGPoint(x:551,y:y))
            path.addCurve(to:CGPoint(x:452-60*strength,y:y+30),
                          control1:CGPoint(x:513,y:y-35),control2:CGPoint(x:486,y:y+11))
        }
        wind.path=path
        let dash=CABasicAnimation(keyPath:"lineDashPhase")
        dash.fromValue=0
        dash.toValue = -84
        dash.duration=1/speed
        dash.timeOffset=phase.turns/speed
        dash.repeatCount = .infinity
        dash.timingFunction=CAMediaTimingFunction(name:.linear)
        wind.add(dash,forKey:"breeze")
    }

    private func face(_ live:Bool) {
        steam.removeAllAnimations()
        eyes.removeAllAnimations()
        steam.isHidden = !live
        eyes.isHidden = !live
        guard live else { return }
        let vapor=PandaSprites.steam
        if !vapor.isEmpty {
            steam.opacity=working ? 0.64:1
            steam.add(cycle(vapor,period:3.9),forKey:"steam")
        }
        let frames=PandaSprites.eyelids
        guard frames.count==13 else {return}
        var images=[frames[0]], times=[NSNumber(value:0)]
        for beat in PandaExpression.beats(working:working) {
            for (i,image) in frames.enumerated() {
                images.append(image)
                times.append(NSNumber(value:(beat+Double(i)*0.235/12)/23))
            }
        }
        let blink=cycle(images,period:23)
        blink.keyTimes=times
        eyes.add(blink,forKey:"blink")
    }
    private func sweat(_ sample:MascotReading,live:Bool) {
        for (i,item) in drops.enumerated() {
            item.removeAllAnimations()
            item.isHidden=i>=sample.drops
            guard !item.isHidden else {continue}
            let (x,y,weight)=PandaDrawing.sites[i]
            let scale=weight*(0.84+sample.warmth*0.24)
            func point(_ progress:Double) -> CGPoint {
                let fall=max(0,progress-0.33)
                return CGPoint(x:x+(i==2 ? -1:1)*fall*14,y:Self.height-y-fall*fall*72)
            }
            item.setAffineTransform(CGAffineTransform(rotationAngle:(i==2 ? -14.0:16.0)*Double.pi/180).scaledBy(x:scale,y:scale))
            item.position=point(0.48)
            guard live else {continue}
            let duration=1/drip.speed
            let fall=CAKeyframeAnimation(keyPath:"position")
            fall.values=(0...24).map { NSValue(point:point(Double($0)/24)) }
            let fade=CAKeyframeAnimation(keyPath:"opacity")
            fade.values=[0,1,1,0]
            fade.keyTimes=[0,0.143,0.857,1]
            let grow=CAKeyframeAnimation(keyPath:"transform.scale")
            grow.values=[scale*0.53,scale,scale]
            grow.keyTimes=[0,0.235,1]
            let movement=CAAnimationGroup()
            [fall,fade,grow].forEach { $0.duration=duration }
            movement.animations=[fall,fade,grow]
            movement.duration=duration
            movement.timeOffset=(drip.turns+Double(i)*0.38).truncatingRemainder(dividingBy:1)*duration
            movement.repeatCount = .infinity
            item.add(movement,forKey:"drop")
        }
    }
}
