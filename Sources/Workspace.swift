import SwiftUI
import AppKit
import Combine
import ServiceManagement

enum Page: Int, CaseIterable {
    case home, awake, fans, history, prompts, settings
    var name: String { tr(["总览","常驻控制","风扇控制","运行记录","提示词","设置"][rawValue]) }
    var icon: String { ["house","moon.stars","fanblades","waveform.path.ecg","text.bubble","gearshape"][rawValue] }
}

struct WorkMode: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var symbol: Int
    var color: Int
    var awake: Bool
    var display: Bool
    var fan: Int
    static let symbols = ["house","sparkles","moon.stars","film","bolt.fill","laptopcomputer","hammer","star"]
    static let colors: [Color] = [.teal,.mint,.indigo,.blue,.orange,.green,.purple,.pink]
    var icon: String { Self.symbols[symbol] }
    var tint: Color { Self.colors[color] }
    static let presets = [
        WorkMode(name:"日常使用",symbol:0,color:0,awake:false,display:false,fan:-1),
        WorkMode(name:"AI 持续工作",symbol:1,color:1,awake:true,display:true,fan:2),
        WorkMode(name:"夜间下载",symbol:2,color:2,awake:true,display:false,fan:0),
        WorkMode(name:"视频渲染",symbol:3,color:3,awake:true,display:true,fan:3),
        WorkMode(name:"极限性能",symbol:4,color:4,awake:true,display:true,fan:4)
    ]
    static let fans = ["系统自动","安静","均衡","持续干活","视频创作","极限散热"]
}

struct UserPrompt: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var title = ""
    var body = ""
}

struct KeyBinding: Codable, Equatable {
    var key: String
    var enabled = false
    var modifiers = 0
    static let actions = ["永不休眠","保持屏幕常亮","一键满速","系统自动","打开主窗口","提示词"]
    static let groups = ["⌃⌥","⌃⇧","⌘⌥","⌃⌥⇧","⌘⌥⇧"]
}

struct Options: Codable, Equatable {
    var language = 0, output = 0, appearance = 0, menu = 1
    var panda = false, motion = true, bubbles = true, dock = true
    var autoAwake = false, autoFan = false
    var compact = false, pinned = true, locked = false, floating = false
    var shortcuts = false
    var keys = ["K","L","F","A","W","P"].map { KeyBinding(key:$0) }
    var cards = [0,1,2,3]
    var modes: [WorkMode] = []
    var custom: [UserPrompt] = []
    var favorites: [String] = []
    var recents: [String] = []
    private static let key = "KW2.preferences"
    static func load(from store: UserDefaults) -> Self {
        guard let data = store.data(forKey:key) else { return Self() }
        let decoder = JSONDecoder()
        if let value = try? decoder.decode(Self.self,from:data), value.valid { return value }
        // Older stores without a mascot flag keep their other preferences.
        guard var object = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              object["panda"] == nil else { return Self() }
        object["panda"] = false
        guard let migrated = try? JSONSerialization.data(withJSONObject:object),
              let value = try? decoder.decode(Self.self,from:migrated), value.valid else { return Self() }
        return value
    }
    func store(in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data,forKey:Self.key)
        defaults.set(language,forKey:"KWLanguage")
    }
    var valid: Bool {
        (0...9).contains(language) && (0...9).contains(output) &&
        (0...2).contains(appearance) && (0...4).contains(menu) &&
        keys.count == 6 && keys.allSatisfy { $0.key.utf8.count == 1 && ("ABCDEFGHIJKLMNOPQRSTUVWXYZ").contains($0.key) && KeyBinding.groups.indices.contains($0.modifiers) } &&
        (1...14).contains(cards.count) && cards.allSatisfy { (0..<14).contains($0) } && Set(cards).count == cards.count &&
        modes.count <= 100 && Set(modes.map(\.id)).count == modes.count && modes.allSatisfy {
            WorkMode.symbols.indices.contains($0.symbol) && WorkMode.colors.indices.contains($0.color) && (-1...4).contains($0.fan) && !$0.name.isEmpty && $0.name.count <= 48
        } && custom.count <= 500 && Set(custom.map(\.id)).count == custom.count &&
        custom.allSatisfy { UUID(uuidString:$0.id) != nil && !$0.title.isEmpty && $0.title.count <= 128 && !$0.body.isEmpty && $0.body.count <= 24000 }
    }
}

struct Configuration: Codable {
    var version = 2
    var settings: Options
    var threshold: Int
    var profiles: [CoolingProfile]
}

func readSysctl(_ key: String) -> String {
    var count = 0
    guard sysctlbyname(key, nil, &count, nil, 0) == 0, count > 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: count)
    guard sysctlbyname(key, &buffer, &count, nil, 0) == 0 else { return "" }
    return String(cString: buffer)
}

final class Workspace: ObservableObject {
    let power: PowerController
    let cooling: CoolingController
    let updates = Updates()
    let diagnostics: Bool
    let chip = readSysctl("machdep.cpu.brand_string")
    let model = readSysctl("hw.model")
    var device: String { model == "Mac16,5" ? "MacBook Pro" : model }
    private(set) var navigationDirection: CGFloat = 1
    @Published var page = Page.home {
        willSet {
            if newValue != page { navigationDirection = newValue.rawValue > page.rawValue ? 1 : -1 }
        }
    }
    @Published var options: Options {
        didSet {
            Language.selected = options.language
            guard !diagnostics, options != oldValue else { return }
            options.store(in:.standard)
            didChange?(oldValue)
        }
    }
    @Published var onboarding = false
    @Published var conflicts = Set<Int>()
    @Published var alert: String?
    @Published var selectedMode: WorkMode?
    @Published var historyTarget: ActivityEntry?
    @Published var values = [[Double]](repeating: [],count:14)
    @Published var visible = true
    @Published var foreground = true
    var didChange: ((Options)->Void)?
    private var timer: Timer?
    private var subscriptions = Set<AnyCancellable>()
    init(diagnostics: Bool = false, language: Int = 0) {
        self.diagnostics = diagnostics
        var pref = diagnostics ? Options() : Options.load(from:.standard)
        if diagnostics { pref.language = language }
        options = pref
        Language.selected = pref.language
        power = PowerController(diagnostics: diagnostics)
        cooling = CoolingController(interactive: !diagnostics)
        onboarding = !diagnostics && !UserDefaults.standard.bool(forKey:"KW2.started")
        guard !diagnostics else { return }
        cooling.onEvent = { [weak self] key, issue in self?.power.record("fan", key, issue:issue) }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.measure() }
        cooling.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in
            guard let self else { return }
            let c = self.cooling
            self.power.updateMetrics(cpu:c.cpuTemperature,gpu:c.gpuTemperature,rpm:c.speeds,targets:c.targets)
        }.store(in:&subscriptions)
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on:RunLoop.main).sink { [weak self] _ in
                if ProcessInfo.processInfo.thermalState == .critical { self?.cooling.automatic() }
            }.store(in:&subscriptions)
    }
    private var previousTicks: host_cpu_load_info?
    func measure() {
        var ticks = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride/MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_,host) }
        let status = withUnsafeMutablePointer(to:&ticks) { ptr in
            ptr.withMemoryRebound(to:integer_t.self, capacity:Int(count)) { host_statistics(host,HOST_CPU_LOAD_INFO,$0,&count) }
        }
        var load: Double?
        if status == KERN_SUCCESS {
            if let old = previousTicks {
                let a = ticks.cpu_ticks, b = old.cpu_ticks
                let busy = Double(a.0 &- b.0) + Double(a.1 &- b.1) + Double(a.3 &- b.3)
                let total = busy + Double(a.2 &- b.2)
                if total > 0 { load = 100 * busy / total }
            }
            previousTicks = ticks
        }
        var memory = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride/MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &memory) { ptr in
            ptr.withMemoryRebound(to:integer_t.self,capacity:Int(n)) { host_statistics64(host,HOST_VM_INFO64,$0,&n) }
        }
        let active = ok == KERN_SUCCESS ? Double(memory.active_count) * Double(vm_kernel_page_size) / 1073741824 : nil
        var next = values
        let readings: [Double?] = [cooling.cpuTemperature,cooling.gpuTemperature,cooling.speeds.first.map(Double.init),cooling.speeds.dropFirst().first.map(Double.init),power.snapshot.batteryPercent.map(Double.init),load,active,nil,nil,nil,nil,nil,SupplementalReadings.gpu(),SupplementalReadings.watts()]
        for (index,number) in readings.enumerated() {
            if let number, number.isFinite {
                next[index].append(number)
                if next[index].count > 48 { next[index].removeFirst() }
            } else { next[index] = [] }
        }
        values = next
    }
    var scheme: ColorScheme? { options.appearance == 0 ? nil : (options.appearance == 1 ? .light : .dark) }
    var modes: [WorkMode] { WorkMode.presets + options.modes }
    var activeMode: WorkMode? {
        guard !power.isBusy, !power.attention else { return nil }
        if let mode = selectedMode, modes.contains(mode), mode.awake == power.isEnabled,
           mode.display == power.keepDisplayOn, mode.display == power.displayActive,
           cooling.confirmsPreset(mode.fan) { return mode }
        if !power.isEnabled && !power.keepDisplayOn && cooling.confirmsPreset(-1) { return WorkMode.presets[0] }
        return nil
    }
    func apply(_ mode: WorkMode) {
        guard !diagnostics, !power.isBusy, power.phase != .recoveryRequired else { return }
        selectedMode = mode
        power.setMode(awake:mode.awake,display:mode.display)
        cooling.cancelPendingResume()
        if mode.fan < 0 { cooling.automatic() }
        else if cooling.canControl { cooling.applyPreset(mode.fan) }
        else if cooling.sample.fanCount != 0 {
            let reason = tr("本次未应用风扇设置。") + " " + cooling.status
            alert = reason
            power.record("fan", reason, issue:true)
        }
    }
    func finishIntro() {
        onboarding = false
        if !diagnostics { UserDefaults.standard.set(true,forKey:"KW2.started") }
    }
    func shutdown() { timer?.invalidate(); cooling.shutdown() }
}

extension PowerController {
    var stateTitle: String {
        if repairingPower { return tr("正在恢复") }
        switch phase {
        case .on: return tr("已持续运行")
        case .off: return tr(displayActive ? "仅保持亮屏" : "待机中")
        case .failed: return tr("操作未完成")
        case .recoveryRequired: return tr("需要恢复系统设置")
        case .starting: return tr("正在开启")
        case .stopping: return tr("正在恢复")
        }
    }
    var attention: Bool { phase == .failed || phase == .recoveryRequired || interrupted }
}
