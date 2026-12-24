#if KW_MOTION_TEST
import AppKit
import SwiftUI

/// Runs the same views in a diagnostic window, with real read-only telemetry.
/// Use CPU time (user + kernel) rather than whole-machine load so other apps
/// and build jobs cannot be mistaken for this app's rendering.
@MainActor func measureMotion(_ w:Workspace,window:NSWindow) {
    precondition(w.diagnostics && !w.power.isEnabled)
    func cpu() -> Double {
        var r = rusage()
        precondition(getrusage(RUSAGE_SELF,&r)==0)
        return Double(r.ru_utime.tv_sec+r.ru_stime.tv_sec)+Double(r.ru_utime.tv_usec+r.ru_stime.tv_usec)/1_000_000
    }
    let clock = { ProcessInfo.processInfo.systemUptime }
    window.ignoresMouseEvents = true
    window.alphaValue = 0.015
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    w.options.appearance=2
    window.appearance=NSAppearance(named:.darkAqua)
    w.visible=true
    func measure(_ page:Page, motion:Bool, panda:Bool, shown:Bool = true) {
        if page == .fans && !w.cooling.hasFans {return}
        w.visible=shown
        w.options.motion=motion
        w.options.panda=panda
        w.page=page
        RunLoop.main.run(until:Date().addingTimeInterval(0.65))
        let start=clock(), before=cpu()
        RunLoop.main.run(until:Date().addingTimeInterval(4.65))
        let used=(cpu()-before)*100/(clock()-start)
        print("Page",page.name,"Motion",motion,"Panda",panda,"Visible",shown,"CPU single core",String(format:"%.2f%%",used))
        fflush(stdout)
    }
    measure(.fans,motion:false,panda:false)
    measure(.fans,motion:true,panda:false)
    measure(.fans,motion:true,panda:false,shown:false)
    measure(.home,motion:true,panda:false)
    measure(.home,motion:true,panda:true)
    measure(.home,motion:true,panda:true,shown:false)
    print("PASS read-only benchmark")
}
#endif
