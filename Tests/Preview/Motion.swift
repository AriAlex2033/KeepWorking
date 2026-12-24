import SwiftUI
import ImageIO
import UniformTypeIdentifiers

private struct SceneExample: View {
    var rpm: Int
    var degrees: Int
    var time: Double
    var body: some View {
        let reading = MascotReading(speeds:[rpm],cpu:Double(degrees),gpu:nil)
        let panda = PandaScene(reading:reading,animate:true,working:rpm>0)
        return VStack(spacing:6) {
            panda.art(time:time,angle:time*2*Double.pi*reading.revolutions).frame(width:318,height:212)
            HStack(spacing:10) {
                Label("\(rpm.description) RPM",systemImage:"fanblades")
                Label("\(degrees.description)°C",systemImage:"thermometer.medium")
            }.font(.system(size:15,weight:.semibold,design:.rounded)).foregroundColor(Color(kw:0x214652))
        }
    }
}

@MainActor func renderMotion(_ path:URL) throws {
    let frames = 80
    let url = path.appendingPathComponent("桌扇与汗滴-模拟读数.gif")
    guard let writer = CGImageDestinationCreateWithURL(url as CFURL,UTType.gif.identifier as CFString,frames,nil) else { fatalError() }
    let repeatGIF = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount:0]] as CFDictionary
    CGImageDestinationSetProperties(writer,repeatGIF)
    for n in 0..<frames {
        autoreleasepool {
            let t = Double(n)*0.05
            let body = VStack(spacing:12) {
                HStack {
                    Text("干活不能停").font(.system(size:20,weight:.bold))
                    Spacer()
                    Text("风扇与温度动效  ·  模拟读数").font(.system(size:14,weight:.medium))
                }.padding(.horizontal,6).foregroundColor(Color(kw:0x214652))
                HStack(spacing:18) {
                    SceneExample(rpm:0,degrees:45,time:t)
                    SceneExample(rpm:1450,degrees:72,time:t)
                    SceneExample(rpm:5400,degrees:90,time:t)
                }
            }.padding(24).background(LinearGradient(colors:[Color(kw:0xf1fff7),Color(kw:0xdaefff),Color(kw:0xc6f6e2)],startPoint:.topLeading,endPoint:.bottomTrailing))
            let renderer = ImageRenderer(content:body)
            renderer.scale = 1
            guard let frame = renderer.cgImage else { fatalError() }
            CGImageDestinationAddImage(writer,frame,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:0.05]] as CFDictionary)
        }
    }
    precondition(CGImageDestinationFinalize(writer))
    guard let check = CGImageSourceCreateWithURL(url as CFURL,nil) else { fatalError() }
    precondition(CGImageSourceGetCount(check) == frames)
    print("Motion render OK",frames)
}

@MainActor func verifyPoses(_ path:URL) throws {
    let body = VStack(spacing:4) {
        ForEach([false,true],id:\.self) { working in
            HStack(spacing:4) {
                ForEach([0.0,0.04,0.10,0.18,0.24],id:\.self) { dt in
                    let time = (working ? 3.4 : 2.2) + dt
                    let scene = PandaScene(reading:.init(speeds:[1400],cpu:58,gpu:40),animate:true,working:working)
                    scene.art(time:time,angle:time).frame(width:370,height:246)
                }
            }
        }
    }.background(Color(kw:0xb9eee4))
    let renderer = ImageRenderer(content:body)
    guard let frame = renderer.cgImage else { fatalError() }
    try NSBitmapImageRep(cgImage:frame).representation(using:.png,properties:[:])!.write(to:path.appendingPathComponent("动作检查.png"))

    // Compare each part with the unmodified illustration with animation off.
    func pixels(_ image: CGImage, _ rect: CGRect) -> Data {
        let w = Int(rect.width), h = Int(rect.height)
        let crop = image.cropping(to: rect)!
        let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                            space:CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(crop,in:CGRect(x:0,y:0,width:w,height:h))
        return Data(bytes:ctx.data!,count:w*h*4)
    }
    let paws = CGRect(x:267,y:322,width:265,height:140)
    let mug = CGRect(x:9,y:386,width:93,height:89)
    let eyes = CGRect(x:266,y:184,width:146,height:53)
    let fan = CGRect(x:590,y:265,width:93,height:87)
    func raster(_ working:Bool, _ time:Double, _ animate:Bool) -> CGImage {
        let scene = PandaScene(reading:.init(speeds:[4850],cpu:90,gpu:72),animate:animate,working:working)
        let render = ImageRenderer(content:scene.art(time:time,angle:animate ? time*2.77:0).frame(width:800,height:533))
        render.scale = 1
        return render.cgImage!
    }
    let original = raster(false, 0, false)
    let staticPaws = pixels(original, paws), staticMug = pixels(original, mug)
    var total = 0
    for working in [false, true] {
        // Cover the old 23 s / 30 s reaching loops and the new eyelid positions.
        let times = (0...120).map { Double($0)/4 } + [0.1,0.4,0.8,1.28,1.85,2.24,2.3,2.38,3.44,3.5,3.58]
        for t in times {
            autoreleasepool {
                let img = raster(working, t, true)
                precondition(pixels(img,paws) == staticPaws, "Moving paw or sleeve at \(t)")
                precondition(pixels(img,mug) == staticMug, "Moving cup at \(t)")
                total += 1
            }
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let blink = raster(working, working ? 3.5:2.3, true)
            precondition(pixels(blink,eyes) != pixels(original,eyes))
        }
    }
    precondition(pixels(raster(true, 1.0, true),fan) != pixels(original,fan))
    print("Pose checks OK", total, "frames, both sleeves, paws and cup unchanged")
}
