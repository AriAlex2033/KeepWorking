import AppKit
import QuartzCore
import SwiftUI

/// Use one small Core Animation layer per tachometer. Only a change in
/// measured RPM updates the animation, so the chart and cards don't have
/// to be laid out and drawn again for every degree of rotation.
struct LiveFanSymbol: View {
    @Environment(\.interfaceMotion) private var motion
    let rpm:Int?
    let color:Color
    var size:CGFloat = 17

    var body: some View {
        let speed = motion ? MascotReading(speeds:rpm.map { [$0] } ?? [],cpu:nil,gpu:nil).revolutions * 0.58 : 0
        FanGlyphHost(speed:speed,color:color,size:size)
            .frame(width:size,height:size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct FanGlyphHost: NSViewRepresentable {
    let speed:Double
    let color:Color
    let size:CGFloat
    func makeNSView(context:Context) -> FanGlyphView { FanGlyphView(size:size) }
    func updateNSView(_ view:FanGlyphView,context:Context) {
        view.set(speed:speed,tint:NSColor(color))
    }
    static func dismantleNSView(_ view:FanGlyphView,coordinator:()) { view.stop() }
}

final class FanGlyphView: NSView {
    let blade = CALayer()
    private let symbol: NSImage?
    private var tint: NSColor?
    private var phase = RotorPhase()
    private var target = 0.0
    private static let rotation = "fan.rotation"
    init(size:CGFloat) {
        symbol = NSImage(systemSymbolName:"fanblades",accessibilityDescription:nil)?
            .withSymbolConfiguration(.init(pointSize:size,weight:size>19 ? .medium:.regular))
        super.init(frame:NSRect(x:0,y:0,width:size,height:size))
        wantsLayer = true
        blade.contentsGravity = .resizeAspect
        blade.contentsScale = 3
        blade.bounds = bounds
        blade.position = CGPoint(x:bounds.midX,y:bounds.midY)
        layer?.addSublayer(blade)
        setAccessibilityElement(false)
    }
    required init?(coder:NSCoder) { nil }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blade.bounds = bounds
        blade.position = CGPoint(x:bounds.midX,y:bounds.midY)
        CATransaction.commit()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rotate(window == nil ? 0:target)
    }
    func set(speed:Double,tint:NSColor) {
        if self.tint != tint || blade.contents == nil, let symbol {
            // AppKit owns the view's backing layer and can reset its anchor.
            // Rotate a separate centered layer with a high-resolution symbol.
            let side = 96
            if let image = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:side,pixelsHigh:side,
                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
               let context = NSGraphicsContext(bitmapImageRep:image) {
                let rect=CGRect(x:0,y:0,width:side,height:side)
                let ratio=min(rect.width/symbol.size.width,rect.height/symbol.size.height)
                let size=CGSize(width:symbol.size.width*ratio,height:symbol.size.height*ratio)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                NSColor.clear.setFill()
                rect.fill(using:.copy)
                symbol.draw(in:CGRect(x:(rect.width-size.width)/2,y:(rect.height-size.height)/2,
                                      width:size.width,height:size.height))
                tint.setFill()
                rect.fill(using:.sourceIn)
                NSGraphicsContext.restoreGraphicsState()
                self.tint = tint
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                blade.contents = image.cgImage
                CATransaction.commit()
            }
        }
        target = speed.isFinite ? min(3,max(0,speed)):0
        rotate(window == nil ? 0:target)
    }
    func stop() { target = 0; rotate(0) }

    private func rotate(_ speed:Double) {
        guard speed != phase.speed || (speed>0 && blade.animation(forKey:Self.rotation)==nil) else { return }
        let time=CACurrentMediaTime()
        phase.change(to:speed,at:time)
        let angle = -phase.phase(at:time)*2*Double.pi
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blade.removeAnimation(forKey:Self.rotation)
        blade.transform = CATransform3DMakeRotation(angle,0,0,1)
        if speed > 0 {
            let turn = CABasicAnimation(keyPath:"transform.rotation.z")
            turn.fromValue = angle
            turn.toValue = angle-2*Double.pi
            turn.duration = 1/speed
            turn.repeatCount = .infinity
            turn.timingFunction = CAMediaTimingFunction(name:.linear)
            blade.add(turn,forKey:Self.rotation)
        }
        CATransaction.commit()
    }
}
