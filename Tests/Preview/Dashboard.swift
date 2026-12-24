import AppKit
import SwiftUI

private final class SamplePower: PowerGuarding {
    var pending = false
    var running = false
    var ownsActiveSession = false
    var original: Bool? = false
    private var done: ((PowerSessionResult)->Void)?
    func start(recover:Bool,completion:@escaping (PowerSessionResult)->Void) {
        running = true
        ownsActiveSession = true
        done = completion
    }
    func heartbeat() throws {}
    func requestStop() {
        running = false
        ownsActiveSession = false
        done?(.finished)
        done = nil
    }
}

@MainActor func previewPanel(_ workspace:Workspace, directory:URL) throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("KW-UI-"+UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:scratch) }
    let hardware = SamplePower()
    let clock = Date().addingTimeInterval(-4438)
    let power = PowerEnvironment(now:{ clock }, power:{
        PowerSnapshot(sleepDisabled:hardware.ownsActiveSession,lidClosed:false,onBattery:false,batteryPercent:100)
    },thermal:{ .nominal },panel:{ .init(onlineBuiltIn:1,onlineExternal:true,hasAwakeBuiltIn:true) },
        canConfigure:{false},isLocked:{false})
    let assertions = AwakeAssertions(backend:.init(acquire:{ $0 ? 1:2 },valid:{ _ in true },release:{ _ in },wake:{ 0 }))
    let log = ActivityLog(directory:scratch,clock:{clock})
    let control = PowerController(inputs:power,guardian:hardware,assertions:assertions,
                                  panel:PanelSession { _,_ in fatalError("Unexpected display action") },log:log)
    control.setMode(awake:true,display:true)
    control.refresh()
    control.receive(.network("Wi-Fi 路径可用"))
    control.receive(.signal(-53))
    let closed = Date().addingTimeInterval(-105)
    let lid = ActivityEntry(date:closed,kind:"lid",title:"已合盖",awake:true,display:true,lidClosed:true,
                            panelAwake:true,displayRequested:true,externalCount:1)
    log.append(lid)
    log.append(.init(date:closed.addingTimeInterval(0.12),kind:"panel",title:"内屏已离线",issue:true,lidClosed:true,panelAwake:false))
    log.append(.init(date:closed.addingTimeInterval(0.54),kind:"panel",title:"内屏已上线",lidClosed:true,panelAwake:true))
    log.append(.init(date:closed.addingTimeInterval(2.1),kind:"lid",title:"已开盖",lidClosed:false,panelAwake:true))
    log.append(.init(date:closed.addingTimeInterval(0.03),kind:"panel",title:"内屏供电中断",lidClosed:true,
                     duration:0.514,panelAwake:false,auditedClosure:lid.id))
    precondition(log.recent.first?.lidClosed == false && LidObservation.latest(log.recent)?.outcome == .powerCut(0.514))
    let sensor = CoolingController(monitoring:false,interactive:false)
    sensor.receive(.init(cpu:68.4,gpu:54.0,fanCount:2,speeds:[2458,2683],targets:[2500,2700],
                         limits:[1350...5777,1350...5777],modes:[0,0],testMode:0,localLayout:true))
    workspace.options.favorites = [workspace.promptList[0].id]
    workspace.values[0] = [62,63,62,61,63,65,67,65,63,64,67,73,75,69,66,65,68,66,63,62,61,63,65,66,64,64,63,63,64,65,67,70,76,74,72,66,66,68,68]
    workspace.values[1] = [46,45,47,47,46,48,50,50,49,46,47,51,53,51,51,49,47,46,47,46,46,46,49,48,49,52,55,57,56,56,52,51,53,55,56,56,54]
    workspace.values[5] = [27]
    workspace.values[6] = [18.2]
    workspace.values[12] = [16]
    workspace.values[13] = [32.4]
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:392,height:546),styleMask:.borderless,backing:.buffered,defer:false)
    window.isReleasedWhenClosed = false
    for (lang,dark,short) in [(1,true,false),(1,false,false),(3,false,false),(6,true,false),(7,false,false),(8,true,false),
                              (2,false,false),(4,false,false),(5,true,false),(9,true,false),(1,true,true),(0,true,false)] {
        workspace.options.appearance = dark ? 2:1
        workspace.options.language = lang
        let compact = Language.resolve(lang) < 2
        for screen in [false,true] {
            let sentence = PowerSwitchCopy.subtitle(screen:screen) as NSString
            let width = sentence.size(withAttributes:[.font:NSFont.systemFont(ofSize:11)]).width
            let available = (StatusDashboard.width-22-26-22-1)/2 - (compact ? 29:0)
            precondition(width * 0.83 <= available, "Caption would truncate in menu: "+(sentence as String))
        }
        if lang == 0 {
            control.setMode(awake:false,display:false)
            sensor.receive(.init(fanCount:0))
            workspace.options.favorites = []
        }
        window.appearance = NSAppearance(named:dark ? .darkAqua:.aqua)
        var panel = StatusDashboard(workspace:workspace,availableHeight:short ? 390:810) { _ in }
        panel.p = control
        panel.log = log
        panel.fan = sensor
        let host = NSHostingController(rootView:panel)
        host.sizingOptions = [.preferredContentSize]
        let size = host.view.fittingSize
        let expectedHeight = short ? 390.0 : (lang == 0 ? 432 : 562)
        print("Panel",lang,dark,short,"size",size)
        precondition(abs(size.width - StatusDashboard.width)<1 && abs(size.height - expectedHeight)<1.1)
        window.contentViewController = host
        window.setContentSize(size)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.view.layoutSubtreeIfNeeded()
        guard let bitmap = host.view.bitmapImageRepForCachingDisplay(in:host.view.bounds) else { fatalError() }
        host.view.cacheDisplay(in:host.view.bounds,to:bitmap)
        let name="菜单栏-\(lang)-\(dark ? "深色":"浅色")\(short ? "-小屏":"").png"
        try bitmap.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent(name))
        window.contentViewController = nil
    }
    control.stop { precondition($0) }
    control.finishLogging()
    sensor.shutdown()
    print("PASS: panel layout in all languages, short display and fanless variant, synthetic data only")
}
