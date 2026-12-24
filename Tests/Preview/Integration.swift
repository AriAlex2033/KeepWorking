import AppKit
import SwiftUI

@MainActor func verifyControls(_ w:Workspace) throws {
    precondition(w.diagnostics && !w.onboarding && !w.power.isEnabled && !w.power.displayActive)
    precondition(!w.options.panda)
    try verifyPandaPreferences()
    precondition(!w.options.shortcuts && !w.options.keys.contains(where:\.enabled))
    precondition(GlobalKeys().apply(w.options).isEmpty)
    precondition(!w.options.autoAwake && !w.options.autoFan && !w.options.floating)
    precondition(Language.resolve(0,preferred:["zh-TW"]) == 1)
    precondition(Language.resolve(0,preferred:["zh-CN"]) == 0)
    precondition(Language.resolve(0,preferred:["ja-JP"]) == 3)
    precondition(Language.resolve(0,preferred:["it-IT"]) == 2)
    precondition(Language.value("电脑合盖也不休眠。",1) == "电脑合盖也不休眠。")
    precondition(Language.value("电脑合盖也不休眠。",2).contains("腦"))
    precondition(Language.value("电脑合盖也不休眠。",3).contains("lid"))
    precondition(Language.value("电脑合盖屏幕也常亮。",1) == "电脑合盖屏幕也常亮。")
    precondition(Language.value("电脑合盖屏幕也常亮。",2) == "電腦合蓋屏幕也常亮。")
    precondition(Language.value("电脑合盖屏幕也常亮。",3).contains("lid closed"))
    let initial = w.options
    let rejected = WorkMode(name:"Unapplied",symbol:1,color:1,awake:false,display:false,fan:2)
    w.options.modes = [rejected]
    w.selectedMode = rejected
    precondition(w.activeMode != rejected && !w.cooling.confirmsPreset(2))
    var automatic = rejected
    automatic.fan = -1
    w.options.modes = [automatic]
    w.selectedMode = automatic
    if w.cooling.confirmsPreset(-1) { precondition(w.activeMode == automatic) }
    w.options = initial
    precondition(w.activeMode != automatic)
    w.selectedMode = nil
    print("PASS: unapplied fan policy or deleted work mode cannot remain selected")
    for locale in 1...9 {
        w.options.language = locale
        let caption = PowerSwitchCopy.subtitle(screen:true)
        let hint = PowerSwitchCopy.hint(screen:true)
        precondition(caption == Language.value("电脑合盖屏幕也常亮。",locale))
        precondition(!caption.isEmpty && caption != PowerSwitchCopy.subtitle(screen:false))
        precondition(hint.hasPrefix(caption) && hint.contains(PowerSwitchCopy.lidConditions))
        precondition(PowerSwitchCopy.lidConditions.contains(tr("永不休眠")))
        // Older activity records keep their localized method, with no mode switch.
        precondition(Language.dictionary["合盖检测"] == nil)
        for key in ["经典 1.0.2","提前检测"] {
            precondition(Language.dictionary[key]?.count == 9 && !tr(key).isEmpty)
            if locale > 2 { precondition(tr(key) != key) }
        }
        if locale != 1 { precondition(caption != "电脑合盖屏幕也常亮。") }
        precondition(w.promptList.count == 30)
        precondition(Set(w.promptList.map(\.id)).count == 30)
        for prompt in w.promptList {
            precondition(!prompt.title.isEmpty && prompt.body.count>20)
            if locale >= 3 {
                precondition(prompt.title != Language.value(prompt.title,1) ||
                    prompt.title.range(of:"[一-龥]",options:.regularExpression) == nil || locale == 4)
            }
        }
        print("UI language",Language.names[locale-1],tr("电脑合盖也不休眠。"),w.promptList.first!.title)
    }
    w.options = initial
    let independent = w.options.language
    w.options.output = 3
    precondition(w.options.language == independent)
    w.options.custom = [.init(title:"Local",body:"Leave this untouched")]
    precondition(w.promptList.last?.body == "Leave this untouched")
    let isolated = NSPasteboard.withUniqueName()
    defer { isolated.releaseGlobally() }
    let prompts = w.promptList
    for item in prompts {
        precondition(w.copyPrompt(item,to:isolated))
        precondition(isolated.string(forType:.string) == item.body)
    }
    precondition(w.options.recents.count == 30 && w.options.recents.first == prompts.last?.id)
    precondition(!w.options.recents.contains(prompts[0].id))
    precondition(w.copyPrompt(prompts[1],to:isolated) && w.copyPrompt(prompts[1],to:isolated))
    precondition(w.options.recents.first == prompts[1].id && Set(w.options.recents).count == 30)
    print("PASS: 30 templates and 1 custom text copied on a private pasteboard, recents capped and deduplicated")
    w.options.favorites = [w.promptList[0].id]
    w.options.modes = [.init(name:"My Mode",symbol:6,color:2,awake:true,display:false,fan:2)]
    let snapshot = Configuration(settings:w.options,threshold:10,profiles:[w.cooling.preset(1)])
    let json = try JSONEncoder().encode(snapshot)
    let restored = try JSONDecoder().decode(Configuration.self,from:json)
    precondition(restored.version == 2 && restored.settings == w.options && restored.settings.valid && restored.profiles == snapshot.profiles)
    var invalid = w.options
    invalid.keys.removeAll()
    precondition(!invalid.valid)
    invalid = w.options
    invalid.cards = [1,1,1]
    precondition(!invalid.valid)
    invalid = w.options
    invalid.modes[0].fan = 9
    precondition(!invalid.valid)
    w.options = initial
    let controller = CoolingController(monitoring:false)
    let editor = FanEditor(controller)
    let prior = editor.curve.points.count
    editor.add(.init(x:65,y:3800))
    precondition(editor.curve.points.count == prior+1)
    editor.undo()
    precondition(editor.curve.points.count == prior)
    editor.redo()
    editor.shape(.bezier)
    editor.dragHandle(right:true,to:CGPoint(x:69,y:3900),option:true)
    editor.selectFan(1)
    editor.sample = 88
    precondition(editor.preview(0) > 0 && editor.preview(1) > 0 && controller.mode == .automatic)
    precondition(w.cooling.mode == .automatic && !w.power.isEnabled)
    let release = PublishedVersion(tag_name:"v2.0.10",prerelease:false,draft:false,assets:[
        .init(name:"KeepWorking-2.0.10.dmg",browser_download_url:URL(string:"https://github.com/Example/Binaries/releases/download/v2.0.10/KeepWorking-2.0.10.dmg")!,size:42000)
    ])
    let newer = try release.candidate(repo:"Example/Binaries",installed:"2.0.9")
    let same = try release.candidate(repo:"Example/Binaries",installed:"2.0.10")
    let invalidRepo = try? release.candidate(repo:"Example/Invalid",installed:"2.0.8")
    precondition(newer != nil && same == nil && invalidRepo == nil)
    precondition(!Updates.accepts(Bundle.main.bundleURL,team:"1234567890"))
    print("PASS • modes, settings round trip, import rejection, editor, template languages and signed update filters")
}
