import AppKit
import SwiftUI

@MainActor func verifyPandaPreferences() throws {
    let name = "local.ari.KWPreview.Panda.\(UUID().uuidString)"
    let store = UserDefaults(suiteName:name)!
    defer { store.removePersistentDomain(forName:name) }
    var fresh = Options.load(from:store)
    precondition(!fresh.panda && !fresh.shortcuts && !fresh.autoFan && !fresh.autoAwake)
    precondition(store.data(forKey:"KW2.preferences") == nil)
    fresh.language = 3
    fresh.appearance = 2
    fresh.custom = [.init(title:"Example",body:"Example prompt")]
    for show in [false,true,false,true] {
        fresh.panda = show
        fresh.store(in:store)
        precondition(Options.load(from:UserDefaults(suiteName:name)!) == fresh)
    }
    var old = try JSONSerialization.jsonObject(with:JSONEncoder().encode(fresh)) as! [String:Any]
    old.removeValue(forKey:"panda")
    store.set(try JSONSerialization.data(withJSONObject:old),forKey:"KW2.preferences")
    fresh.panda = false
    precondition(Options.load(from:store) == fresh)
    store.set(Data("invalid".utf8),forKey:"KW2.preferences")
    precondition(Options.load(from:store) == Options())
    print("PASS: isolated first launch hides mascot. Explicit on/off persist. Missing legacy flag preserves other choices. Invalid data safe.")
}

@MainActor func renderPandaGlyphs(_ path: URL) throws {
    // Render the production buttons, including their real symbol weight, theme
    // and hit-area spacing. No replica of the toolbar or hard-coded icon tint.
    let sheet = HStack(spacing: 0) {
        ForEach([false, true], id: \.self) { dark in
            VStack(alignment: .leading, spacing: 18) {
                ForEach([false, true], id: \.self) { shown in
                    HStack(spacing: 18) {
                        Text(shown ? "已显示" : "已隐藏")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(dark ? Color(kw: 0xc6dae2) : Color(kw: 0x405868))
                        ToolbarButtons(pandaVisible: shown, toggleAppearance: {}, togglePanda: {})
                    }
                }
            }
            .padding(.vertical, 22).padding(.horizontal, 26)
            .background(dark ? Color(kw: 0x14222d) : Color(kw: 0xf6f9fb))
            .environment(\.colorScheme, dark ? .dark : .light)
        }
    }.fixedSize()

    for scale in [1, 2] {
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = CGFloat(scale)
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        else { fatalError("Cannot render toolbar") }
        try png.write(to: path.appendingPathComponent("Panda-\(scale)x.png"))
        print("Panda", scale, "x", cg.width, cg.height)
    }
}
