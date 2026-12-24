import Foundation

enum Language {
    static let codes = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "de", "fr", "es", "pt"]
    static let names = ["简体中文","繁體中文","English","日本語","한국어","Deutsch","Français","Español","Português"]
    private static let automatic = resolve(0,preferred:Locale.preferredLanguages)
    static var selected = UserDefaults.standard.integer(forKey: "KWLanguage")
    static func resolve(_ choice: Int, preferred: [String] = Locale.preferredLanguages) -> Int {
        if (1...names.count).contains(choice) { return choice - 1 }
        for name in preferred {
            let locale = Locale(identifier: name)
            guard let code = locale.language.languageCode?.identifier else { continue }
            if code == "zh" { return locale.language.script?.identifier == "Hant" ? 1 : 0 }
            if let index = codes.firstIndex(of: code) { return index }
        }
        return 2
    }
    static let dictionary: [String:[String]] = {
        var result = [String:[String]]()
        for url in Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [] {
            if let data = try? Data(contentsOf: url), let new = try? JSONDecoder().decode([String:[String]].self, from: data) {
                result.merge(new.filter { $0.value.count == 9 }) { old,_ in old }
            }
        }
        for url in Bundle.main.urls(forResourcesWithExtension: "tsv", subdirectory: nil) ?? [] {
            guard let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in source.split(separator: "\n") {
                var words = line.components(separatedBy: "|")
                guard words.count == 8 else { continue }
                words.insert(words[0].applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? words[0], at: 1)
                result[words[0]] = words
            }
        }
        return result
    }()
    static func value(_ text: String, _ choice: Int) -> String {
        guard let values = dictionary[text] else { return text }
        return values[choice == 0 ? automatic:resolve(choice,preferred:[])]
    }
}
func tr(_ text: String) -> String { Language.value(text, Language.selected) }

/// Keep labels consistent across the overview, power page, setup and menu.
enum PowerSwitchCopy {
    static func subtitle(screen: Bool) -> String {
        tr(screen ? "电脑合盖屏幕也常亮。" : "电脑合盖也不休眠。")
    }
    static var lidConditions: String {
        tr("合盖常亮需同时开启“永不休眠”。连接外屏时，内屏可能先短暂熄灭再亮起。")
    }
    static func hint(screen: Bool) -> String {
        let label = subtitle(screen:screen)
        return screen ? label + " " + lidConditions : label
    }
}

func appName() -> String {
    switch Language.resolve(Language.selected) {
    case 0: return "干活不能停"
    case 1: return "幹活不能停"
    default: return "Keep Working"
    }
}
func durationText(_ start: Date?, now: Date = Date()) -> String {
    let total = max(0, Int(now.timeIntervalSince(start ?? now)))
    return String(format: "%02d:%02d:%02d", total/3600, total/60%60, total%60)
}
