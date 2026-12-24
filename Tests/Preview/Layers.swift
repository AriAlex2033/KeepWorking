#if KW_MOTION_TEST
import SwiftUI
import QuartzCore
import AppKit

@MainActor func verifyPandaLayers(_ path:URL) throws {
    let size=NSRect(x:0,y:0,width:800,height:800/1.5)
    let window=NSWindow(contentRect:size,styleMask:.borderless,backing:.buffered,defer:false)
    let view=PandaLayerView(frame:size)
    window.contentView!.addSubview(view)
    window.alphaValue=0.015
    window.ignoresMouseEvents=true
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    func set(_ speed:Int?,_ temperature:Double?,live:Bool=true,working:Bool=false) {
        let reading=MascotReading(speeds:speed.map { [$0] } ?? [],cpu:temperature,gpu:nil)
        view.update(reading,active:live,working:working)
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until:Date().addingTimeInterval(0.06))
        precondition(view.drops.filter { !$0.isHidden }.count == reading.drops)
    }
    func period()->Double {view.wheel.animation(forKey:"fan")?.duration ?? 0}
    set(nil,nil)
    precondition(period()==0 && view.wind.isHidden)
    set(0,35)
    precondition(period()==0 && view.wheel.contents != nil)
    set(1500,70)
    let slow=period()
    precondition(slow>0 && !view.wind.isHidden)
    guard let spin=view.wheel.animation(forKey:"fan") as? CAKeyframeAnimation,
          let eyes=view.eyes.animation(forKey:"blink") as? CAKeyframeAnimation,
          let steam=view.steam.animation(forKey:"steam") as? CAKeyframeAnimation else { preconditionFailure() }
    precondition(spin.values?.count==24 && eyes.values?.count==53 && steam.values?.count==48)
    let contents=view.wheel.presentation()?.contents
    RunLoop.main.run(until:Date().addingTimeInterval(0.11))
    let other=view.wheel.presentation()?.contents
    print("Wheel contents advanced",contents != nil && other != nil && !((contents as AnyObject?) === (other as AnyObject?)))
    set(5000,98,working:true)
    precondition(period()>0 && period()<slow && view.drops.allSatisfy { $0.animation(forKey:"drop") != nil })
    precondition((view.eyes.animation(forKey:"blink") as? CAKeyframeAnimation)?.values?.count==40)
    set(0,93)
    precondition(period()==0 && view.wind.isHidden)
    set(1500,78,live:false)
    precondition(view.stage.sublayers!.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
    set(1500,78)
    view.removeFromSuperview()
    precondition(view.stage.sublayers!.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
    print("PASS illustrated fan stops for nil/0, accelerates, eyelids, vapor, 0–5 drops and complete pause")
    fflush(stdout)
}
#endif
