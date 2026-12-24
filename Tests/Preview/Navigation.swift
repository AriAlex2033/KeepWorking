#if KW_MOTION_TEST
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum MotionProbe {
    static var samples = [CGFloat]()
    static var renderRate = 1.0
    static func record(_ y:CGFloat) {
        if samples.last != y { samples.append(y) }
    }
}

@MainActor func verifyNavigation(_ w:Workspace,window:NSWindow,root:NSView,path:URL) throws {
    precondition(w.diagnostics && !w.power.isEnabled)
    precondition(InteractionMotion.available(true,reduced:false,visible:true))
    precondition(!InteractionMotion.available(false,reduced:false,visible:true))
    precondition(!InteractionMotion.available(true,reduced:true,visible:true))
    precondition(!InteractionMotion.available(true,reduced:false,visible:false))
    func advance(_ time:TimeInterval) {
        RunLoop.main.run(until:Date().addingTimeInterval(time))
        root.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
    let clock = { ProcessInfo.processInfo.systemUptime }
    window.ignoresMouseEvents = true
    window.alphaValue = 0.015
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    try verifyPandaLayers(path)
    // Exercise a real AppKit symbol independently of the fan hardware.
    let glyph=FanGlyphView(size:23)
    let fixture = NSWindow(contentRect:NSRect(x:0,y:0,width:23,height:23),
                           styleMask:.borderless,backing:.buffered,defer:false)
    fixture.contentView!.addSubview(glyph)
    glyph.layoutSubtreeIfNeeded()
    let layer=glyph.blade
    func period() -> CFTimeInterval? { layer.animation(forKey:"fan.rotation")?.duration }
    glyph.set(speed:0,tint:.systemMint)
    precondition(period() == nil)
    glyph.set(speed:0.25,tint:.systemMint)
    advance(0.025)
    print("Animation period",period() ?? -1,"center",layer.anchorPoint,"has image",layer.contents != nil,"attached",glyph.window != nil)
    fflush(stdout)
    precondition(period()==4 && layer.anchorPoint==CGPoint(x:0.5,y:0.5) && layer.contents != nil)
    glyph.set(speed:1.25,tint:.systemMint)
    advance(0.025)
    precondition(period()==0.8)
    glyph.set(speed:0,tint:.systemMint)
    precondition(period() == nil)
    glyph.set(speed:0.5,tint:.systemMint)
    glyph.removeFromSuperview()
    precondition(period() == nil)
    print("PASS fan layer: stopped, 4 s/turn, 0.8 s/turn, stopped, detached")
    w.options.panda=true
    w.options.motion=true
    w.visible=true
    w.options.appearance=1
    w.page = .home
    window.appearance=NSAppearance(named:.aqua)
    advance(0.75)
    precondition(!MotionProbe.samples.isEmpty,"No selection band rendered")
    let initial = MotionProbe.samples.last!
    print("Selection start",initial)
    var paths = [Page.awake,.fans,.history,.prompts,.settings,.home]
    if !w.cooling.hasFans { paths.removeAll { $0 == .fans } }
    for page in paths {
        let start = MotionProbe.samples.last!
        MotionProbe.samples = [start]
        let previous = w.page
        w.page = page
        precondition(w.navigationDirection == (page.rawValue>previous.rawValue ? 1:-1))
        for _ in 1...30 { advance(0.017) }
        let frames=MotionProbe.samples
        let end=frames.last!
        let between=frames.filter { $0 > min(start,end)+0.1 && $0 < max(start,end)-0.1 }
        print("Live sidebar",page.name,"from",start,"to",end,"intermediate",between.count)
        fflush(stdout)
        precondition(abs(end-start)>35 && between.count >= 2,"Missing selection animation")
        precondition((end-start) * w.navigationDirection > 0)
    }
    precondition(abs(MotionProbe.samples.last!-initial)<0.3)
    w.options.motion=false
    advance(0.15)
    MotionProbe.samples = [initial]
    w.page = .settings
    for _ in 1...20 { advance(0.016) }
    let settled=MotionProbe.samples.last!
    let middle=MotionProbe.samples.filter { $0>initial+0.1 && $0<settled-0.1 }
    print("With motion off: intermediate frames",middle.count)
    precondition(middle.isEmpty && abs(initial-settled)>170)
    w.options.motion=true
    advance(0.1)
    for page in [Page.home,.history,.prompts,.awake,.settings,.home] {
        w.page=page
        advance(0.065)
    }
    advance(0.65)
    precondition(w.page == .home && abs(MotionProbe.samples.last!-initial)<0.3)
    print("PASS rapid reversals settled on correct row. No live power, fan or approval operations.")
    fflush(stdout)
    // Render a compact preview straight from the native SwiftUI views.
    // The test-only playback clock is slowed for bitmap sampling and
    // compensated in the GIF frame delay. No bitmap tweening is used.
    MotionProbe.renderRate = 0.065
    let render:()->CGImage? = {
        let width=885,height=600
        guard let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) else { return nil }
        rep.size=root.bounds.size
        root.cacheDisplay(in:root.bounds,to:rep)
        guard let cg=rep.cgImage else { return nil }
        guard let context=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x:0,y:0,width:width,height:height))
        context.draw(cg,in:CGRect(x:0,y:0,width:width,height:height))
        return context.makeImage()
    }
    var captures = [(CGImage,Double)]()
    if let first=render() { captures.append((first,0.56)) }
    for page in [Page.awake,.fans,.prompts,.home] {
        if page == .fans && !w.cooling.hasFans { continue }
        let start=clock()
        w.page=page
        let previousCount=captures.count
        for index in 1...13 {
            let target=Double(index)*0.03
            advance(max(0.004,target/MotionProbe.renderRate-(clock()-start)))
            autoreleasepool {
                if let image=render() { captures.append((image,0.03)) }
            }
        }
        precondition(captures.count==previousCount+13)
        advance(0.36)
        if let final=render() { captures.append((final,0.5)) }
    }
    let url=path.appendingPathComponent("侧栏与页面切换.gif")
    guard let writer=CGImageDestinationCreateWithURL(url as CFURL,UTType.gif.identifier as CFString,captures.count,nil) else { fatalError() }
    CGImageDestinationSetProperties(writer,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
    for (image,delay) in captures {
        CGImageDestinationAddImage(writer,image,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:delay]] as CFDictionary)
    }
    precondition(CGImageDestinationFinalize(writer))
    print("Native transition preview frames",captures.count)
}
#endif
