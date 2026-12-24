import SwiftUI
import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let options = CommandLine.arguments
let lang = Int(options[2]) ?? 1
let workspace = Workspace(diagnostics:true,language:lang)
let path = URL(fileURLWithPath:options[1])
if options.contains("panda") {
    try MainActor.assumeIsolated { try verifyPandaPreferences(); try renderPandaGlyphs(path) }
    workspace.shutdown()
    exit(0)
}
if options.contains("panel") {
    try MainActor.assumeIsolated { try previewPanel(workspace,directory:path) }
    workspace.shutdown()
    exit(0)
}
if options.contains("poses") { try MainActor.assumeIsolated { try verifyPoses(path) }; exit(0) }
if options.contains("verify") { try MainActor.assumeIsolated { try verifyControls(workspace) } }
if options.contains("motion") { try MainActor.assumeIsolated { try renderMotion(path) } }
let wide = !options.contains("small")
let size = wide ? CGSize(width:1180,height:800) : CGSize(width:1040,height:695)
let window = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
window.titleVisibility = .hidden
window.titlebarAppearsTransparent = true
let host = NSHostingView(rootView:MainView(workspace:workspace))
host.sizingOptions = []
window.contentView = host
window.setContentSize(size)
func waitForUI(_ seconds: Double) {
    RunLoop.current.run(until:Date().addingTimeInterval(seconds))
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
}
waitForUI(1)
for _ in 0..<4 { workspace.measure(); waitForUI(1.6) }
#if KW_MOTION_TEST
if options.contains("bench") {
    MainActor.assumeIsolated { measureMotion(workspace,window:window) }
    workspace.shutdown()
    exit(0)
}
if options.contains("navigation") {
    try MainActor.assumeIsolated { try verifyNavigation(workspace,window:window,root:host,path:path) }
    workspace.shutdown()
    exit(0)
}
#endif
for arg in options.dropFirst(3) {
    guard let index = Int(arg), let page = Page(rawValue:index%10) else { continue }
    workspace.options.appearance = index % 20 >= 10 ? 2:1
    window.appearance = NSAppearance(named:index % 20 >= 10 ? .darkAqua:.aqua)
    workspace.page = page
    workspace.options.panda = index < 20
    waitForUI(0.42)
    let view = window.contentView!.superview!
    guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { fatalError() }
    view.cacheDisplay(in:view.bounds,to:rep)
    let file = path.appendingPathComponent("KW-\(lang)-\(index)\(wide ? "" : "-small").png")
    try rep.representation(using:.png,properties:[:])!.write(to:file)
    print(file.path)
}
workspace.shutdown()
exit(0)
