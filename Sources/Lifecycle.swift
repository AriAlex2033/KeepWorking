import SwiftUI
import AppKit
import Combine

private struct FloatingStatus: View {
    @ObservedObject var w: Workspace
    @ObservedObject var p: PowerController
    @ObservedObject var fan: CoolingController
    var body: some View {
        HStack(spacing:10) {
            if !w.options.compact && w.options.panda {
                PandaScene(reading:fan.mascot,animate:w.options.motion,working:p.isEnabled).frame(maxWidth:105)
            }
            VStack(alignment:.leading,spacing:6) {
                Label(p.stateTitle,systemImage:p.isEnabled ? "bolt.fill":"moon.stars").font(.headline)
                TimelineView(.periodic(from:Date(),by:1)) { time in
                    Text(durationText(p.currentSessionStart,now:time.date)).font(.system(size:w.options.compact ? 17:23,weight:.semibold)).monospacedDigit()
                }
                Text(sensorText(fan,3)).font(.caption).foregroundColor(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength:0)
            VStack {
                Button { w.options.floating = false } label: { Image(systemName:"xmark.circle") }.buttonStyle(.plain)
                Button { w.options.locked.toggle() } label: { Image(systemName:w.options.locked ? "lock":"lock.open") }.buttonStyle(.plain)
            }
        }.padding(12).frame(maxWidth:.infinity,maxHeight:.infinity).background(.regularMaterial)
            .preferredColorScheme(w.scheme)
    }
}

private func sensorText(_ cooling:CoolingController, _ mode:Int) -> String {
    let a = [cooling.cpuTemperature,cooling.gpuTemperature].compactMap{$0}.max().map{String(format:"%.0f°C",$0)}
    let b = cooling.speeds.max().map{"\($0) RPM"}
    return [mode == 2 ? nil:a,mode == 1 ? nil:b].compactMap{$0}.joined(separator:"  ")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSPopoverDelegate {
    private var w: Workspace!
    private var window: NSWindow!
    private var panel: NSPanel?
    private let keys = GlobalKeys()
    private var status: NSStatusItem!
    private var dashboard: NSPopover?
    private var clock: Timer?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier, let other = NSRunningApplication.runningApplications(withBundleIdentifier:id).first(where:{$0.processIdentifier != ProcessInfo.processInfo.processIdentifier}) {
            other.activate(options:[])
            if let url = other.bundleURL { NSWorkspace.shared.openApplication(at:url,configuration:.init()) }
            NSApp.terminate(nil)
            return
        }
        w = Workspace()
        w.updates.schedule()
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:1180,height:800),
                          styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingView(rootView:MainView(workspace:w))
        host.sizingOptions = []
        window.contentView = host
        window.minSize = NSSize(width:1024,height:660)
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1180,height:800)
        window.setContentSize(CGSize(width:min(1180,frame.width),height:min(800,frame.height)))
        window.center()
        window.setFrameAutosaveName("KeepWorking.Main.2")
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        status.button?.target = self
        status.button?.action = #selector(statusPressed(_:))
        status.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        keys.invoke = { [weak self] in self?.performAction($0) }
        w.didChange = { [weak self] old in
            DispatchQueue.main.async { self?.update(old) }
        }
        update(nil)
        clock = Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in self?.refreshStatus() }
        if w.power.phase == .recoveryRequired { w.page = .awake }
        else if CommandLine.arguments.contains("--fans") { w.page = .fans }
        #if SHARED_CONTROL
        let setup = CommandLine.arguments.contains("--setup-control")
        if setup || CommandLine.arguments.contains("--permissions") { w.page = .settings }
        #endif
        showWindow()
        #if SHARED_CONTROL
        if setup {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [weak self] in
                guard let self, !self.quitting else { return }
                SharedControl.shared.request()
            }
            return
        }
        #endif
        if !w.onboarding && w.power.phase == .off {
            if w.options.autoAwake { w.power.startAutomatically() }
            if w.options.autoFan { w.cooling.restoreLast() }
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        w?.foreground = true
        #if SHARED_CONTROL
        SharedControl.shared.refresh()
        #endif
    }
    func applicationDidResignActive(_ notification: Notification) {
        w?.foreground = false
    }

    private func update(_ old: Options?) {
        let next = w.options
        if old?.language != next.language {
            window.title = appName()
            mainMenu()
        }
        if old?.dock != next.dock { NSApp.setActivationPolicy(next.dock ? .regular:.accessory) }
        if old?.appearance != next.appearance {
            NSApp.appearance = w.scheme.map { NSAppearance(named:$0 == .dark ? .darkAqua:.aqua) } ?? nil
        }
        if old?.shortcuts != next.shortcuts || old?.keys != next.keys {
            w.conflicts = keys.apply(next)
        }
        if next.floating {
            if panel == nil {
                let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:320,height:122),styleMask:[.titled,.fullSizeContentView,.resizable,.nonactivatingPanel],backing:.buffered,defer:false)
                panel.titleVisibility = .hidden
                panel.titlebarAppearsTransparent = true
                panel.isReleasedWhenClosed = false
                panel.hidesOnDeactivate = false
                panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
                let view = NSHostingView(rootView:FloatingStatus(w:w,p:w.power,fan:w.cooling).ignoresSafeArea())
                view.sizingOptions = []
                panel.contentView = view
                panel.center()
                panel.setFrameAutosaveName("KeepWorking.Floating.2")
                self.panel = panel
            }
            panel?.level = next.pinned ? .floating:.normal
            panel?.isMovable = !next.locked
            panel?.isMovableByWindowBackground = !next.locked
            panel?.minSize = CGSize(width:next.compact ? 200:300,height:100)
            if old?.compact != next.compact { panel?.setContentSize(NSSize(width:next.compact ? 215:333,height:next.compact ? 102:125)) }
            if old?.floating != true { panel?.orderFrontRegardless() }
        } else { panel?.orderOut(nil) }
        refreshStatus()
    }
    @objc private func statusPressed(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true) {
            closeDashboard()
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            menuNeedsUpdate(menu)
            menu.popUp(positioning:nil,at:NSPoint(x:0,y:sender.bounds.minY),in:sender)
        } else { toggleDashboard() }
    }

    @objc private func toggleDashboard() {
        guard !quitting, let button = status.button else { return }
        if dashboard?.isShown == true { closeDashboard(); return }
        #if SHARED_CONTROL
        SharedControl.shared.refresh()
        #endif
        w.power.refresh()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = w.options.motion && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        pop.delegate = self
        let room = (button.window?.screen?.visibleFrame.height ?? 680) - 32
        let root = StatusDashboard(workspace:w,availableHeight:max(100,room)) { [weak self] tag in
            guard let self, !self.quitting else { return }
            if [4,5,7,8,9,15,16,17].contains(tag) { self.closeDashboard() }
            self.performAction(tag)
            self.refreshStatus()
        }
        let host = NSHostingController(rootView:root)
        host.sizingOptions = [.preferredContentSize]
        pop.contentViewController = host
        pop.contentSize = host.view.fittingSize
        dashboard = pop
        pop.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        if !pop.isShown { dashboard = nil }
    }

    func popoverDidShow(_ notification:Notification) {
        guard let pop = notification.object as? NSPopover, pop === dashboard, pop.isShown,
              let panel = pop.contentViewController?.view.window else { return }
        panel.setAccessibilityLabel(tr("快速面板"))
        // When invoked from the application menu AppKit may otherwise return
        // keyboard focus to the old window as soon as menu tracking ends.
        if panel.canBecomeKey { panel.makeKey() }
    }
    private func closeDashboard() {
        dashboard?.performClose(nil)
    }
    func popoverDidClose(_ notification:Notification) {
        if let closed = notification.object as? NSPopover, closed === dashboard {
            dashboard = nil
        }
    }

    private func refreshStatus() {
        guard let button = status?.button else { return }
        let power = w.power, kind = w.options.menu
        let symbol = power.attention ? "exclamationmark.circle" : power.isEnabled ? "bolt.circle.fill" : power.displayActive ? "sun.max":"laptopcomputer"
        let icon = NSImage(systemSymbolName:symbol,accessibilityDescription:appName())
        icon?.isTemplate = true
        button.image = icon
        button.imagePosition = .imageLeading
        button.font = NSFont.monospacedDigitSystemFont(ofSize:12,weight:.medium)
        let title = kind == 0 ? "" : kind == 4 ? durationText(power.currentSessionStart):sensorText(w.cooling,kind)
        button.title = title.isEmpty ? "" : " "+title
        button.toolTip = appName()+" · "+power.stateTitle
    }

    private func item(_ title:String,_ action:Selector,key:String="",tag:Int=0) -> NSMenuItem {
        let entry = NSMenuItem(title:title,action:action,keyEquivalent:key)
        entry.target = self
        entry.tag = tag
        return entry
    }
    func menuNeedsUpdate(_ menu:NSMenu) {
        menu.removeAllItems()
        let p = w.power, c = w.cooling
        func info(_ text:String) {
            let row = NSMenuItem(title:text,action:nil,keyEquivalent:"")
            row.isEnabled = false
            menu.addItem(row)
        }
        func action(_ key:String, _ index:Int, enabled:Bool=true, checked:Bool=false) {
            let row = item(tr(key),#selector(invokeMenu(_:)),tag:index)
            row.state = checked ? .on:.off
            row.isEnabled = enabled
            menu.addItem(row)
        }
        action("打开主窗口",4)
        info(p.stateTitle+"  "+durationText(p.currentSessionStart))
        if let event = p.log.recent.first(where:{$0.issue}) {
            info(event.date.formatted(date:.abbreviated,time:.shortened)+"  "+tr(event.title))
        }
        menu.addItem(.separator())
        action(p.phase == .recoveryRequired ? "恢复系统设置":"永不休眠",0,enabled:!p.isBusy,checked:p.isEnabled)
        action("保持屏幕常亮",1,enabled:!p.isBusy && p.phase != .recoveryRequired,checked:p.keepDisplayOn)
        action(w.options.floating ? "隐藏悬浮窗":"显示悬浮窗",6)
        if c.hasFans {
            menu.addItem(.separator())
            info(sensorText(c,3))
            info(c.status)
            action("一键满速",2,enabled:c.canControl,checked:c.mode == .full)
            action("系统自动",3,enabled:c.canReturn,checked:!c.canReturn && c.mode == .automatic)
            if c.canControl {
                for i in 0..<5 { action(WorkMode.fans[i+1],10+i) }
            }
        }
        menu.addItem(.separator())
        action("提示词",5)
        let favorites = w.promptList.filter { w.options.favorites.contains($0.id) }
        if !favorites.isEmpty {
            let folder = NSMenuItem(title:tr("收藏"),action:nil,keyEquivalent:"")
            let list = NSMenu()
            for prompt in favorites {
                let row = item(prompt.title,#selector(copyPrompt(_:)))
                row.representedObject = prompt.id
                list.addItem(row)
            }
            folder.submenu = list
            menu.addItem(folder)
        }
        menu.addItem(.separator())
        action("设置",7)
        menu.addItem(item(tr("恢复并退出"),#selector(quit),key:"q"))
    }
    private func mainMenu() {
        let menu = NSMenu()
        let root = NSMenuItem()
        let app = NSMenu()
        app.addItem(item(tr("关于")+" "+appName(),#selector(about)))
        app.addItem(.separator())
        app.addItem(item(tr("设置"),#selector(invokeMenu(_:)),key:",",tag:7))
        app.addItem(item(tr("打开主窗口"),#selector(showWindow)))
        app.addItem(item(tr("快速面板"),#selector(toggleDashboard)))
        app.addItem(.separator())
        app.addItem(item(tr("恢复并退出"),#selector(quit),key:"q"))
        root.submenu = app
        menu.addItem(root)
        let edit = NSMenu(title:tr("编辑"))
        for (label,selector,key) in [("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:tr(label),action:NSSelectorFromString(selector),keyEquivalent:key)
        }
        let container = NSMenuItem()
        container.submenu = edit
        menu.addItem(container)
        NSApp.mainMenu = menu
    }
    @objc private func copyPrompt(_ item:NSMenuItem) {
        if let id = item.representedObject as? String, let prompt = w.promptList.first(where:{$0.id == id}) { w.copyPrompt(prompt) }
    }
    @objc private func invokeMenu(_ sender:NSMenuItem) { performAction(sender.tag) }
    private func performAction(_ tag:Int) {
        guard !quitting else { return }
        switch tag {
        case 0: w.selectedMode = nil; w.power.toggle()
        case 1: if !w.power.isBusy && w.power.phase != .recoveryRequired { w.selectedMode = nil; w.power.keepDisplayOn.toggle() }
        case 2: if w.cooling.canControl { w.cooling.fullSpeed() } else { w.page = .fans; showWindow() }
        case 3: w.cooling.returnToSystem()
        case 4: showWindow()
        case 5: w.page = .prompts; showWindow()
        case 6: w.options.floating.toggle()
        case 7: w.page = .settings; showWindow()
        case 8: w.page = .history; showWindow()
        case 9: w.page = .fans; showWindow()
        case 15: w.page = .awake; showWindow()
        case 16: quit()
        case 10...14: if w.cooling.canControl { w.cooling.applyPreset(tag-10) }
        default: break
        }
    }
    @objc func showWindow() {
        guard let window else { return }
        w.visible = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        w.power.refresh()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options:[.applicationName:appName(),.applicationVersion:"2.0.0 Beta 10",.applicationIcon:Artwork.icon])
    }
    func windowWillClose(_ notification:Notification) { w.visible = false }
    func windowDidChangeOcclusionState(_ notification:Notification) { w.visible = window.occlusionState.contains(.visible) }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows:Bool) -> Bool { showWindow(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard let w else { return .terminateNow }
        guard !quitting else { return .terminateCancel }
        quitting = true
        closeDashboard()
        #if SHARED_CONTROL
        SharedControl.shared.cancelAll()
        #endif
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            w.power.stop { success in
                DispatchQueue.main.async {
                    if success {
                        w.cooling.prepareToQuit { ok in
                            if ok {
                                self.keys.clear()
                                self.clock?.invalidate()
                                w.shutdown()
                                w.power.finishLogging()
                            } else {
                                self.quitting = false
                                w.page = .fans
                                self.showWindow()
                                w.alert = tr("未确认风扇已交回系统")
                            }
                            NSApp.reply(toApplicationShouldTerminate:ok)
                        }
                        return
                    } else {
                        self.quitting = false
                        w.page = .awake
                        self.showWindow()
                        let alert = NSAlert()
                        alert.messageText = tr("睡眠设置尚未恢复")
                        alert.informativeText = w.power.detail
                        alert.addButton(withTitle:tr("返回查看"))
                        alert.runModal()
                    }
                    NSApp.reply(toApplicationShouldTerminate:success)
                }
            }
        }
        return .terminateLater
    }
}
