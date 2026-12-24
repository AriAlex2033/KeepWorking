import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum FanStrings {
    static let presets = CoolingCurve.names

    static func source(_ source: CoolingSource) -> String {
        switch source {
        case .hotspot: return tr("CPU 与 GPU 最高温")
        case .average: return tr("CPU 与 GPU 平均温度")
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        }
    }

    static func response(_ response: CoolingResponse) -> String {
        switch response {
        case .fast: return tr("灵敏")
        case .balanced: return tr("均衡")
        case .gentle: return tr("平稳")
        }
    }

    static func mode(_ mode: CoolingMode) -> String {
        switch mode {
        case .automatic: return tr("系统自动")
        case .full: return tr("满速")
        case .fixed: return tr("固定转速")
        case .curve: return tr("曲线调速")
        }
    }

    static func shape(_ shape: CoolingShape) -> String {
        switch shape {
        case .line: return tr("直线")
        case .smooth: return tr("平滑")
        case .bezier: return tr("手动")
        }
    }

    static func fan(_ index: Int) -> String {
        index == 0 ? tr("左风扇") : tr("右风扇")
    }

    static func rpm(_ value: Int?) -> String {
        guard let value, value >= 0 else { return "—" }
        return value.formatted(.number.grouping(.automatic))
    }
}

/// The main panel and its independent editor share the same draft, selection and history.
/// Changes to the draft are intentionally isolated from the actual cooling mode.
@MainActor
final class FanEditor: NSObject, ObservableObject, NSWindowDelegate {
    private struct Snapshot {
        var profile: CoolingProfile
        var lane: Int
        var selection: Int
    }
    private static weak var current: FanEditor?
    static func shared(_ cooling: CoolingController) -> FanEditor {
        if let current, current.cooling === cooling { return current }
        let editor = FanEditor(cooling)
        current = editor
        return editor
    }

    let cooling: CoolingController
    @Published var selection = 3
    @Published var lane = 0
    @Published var sample = 48.0
    @Published private var undoStack: [Snapshot] = []
    @Published private var redoStack: [Snapshot] = []
    private var gesture: Snapshot?
    private var lastDraft: CoolingProfile
    private var editorWindow: NSWindow?

    init(_ cooling: CoolingController) {
        self.cooling = cooling
        lastDraft = cooling.draft
        super.init()
    }

    var draft: CoolingProfile { cooling.draft }
    var dual: Bool {
        max(cooling.speeds.count, cooling.ranges.count, cooling.targets.count) != 1
    }
    var mayLink: Bool {
        guard dual, cooling.ranges.count >= 2 else { return dual }
        let a = cooling.ranges[0], b = cooling.ranges[1]
        return max(a.lowerBound, b.lowerBound) < min(a.upperBound, b.upperBound)
    }
    var linked: Bool { dual && mayLink && draft.linked }
    var index: Int { dual && !linked ? lane : 0 }
    var limits: ClosedRange<Int> { cooling.range(for: index, linked: linked) }
    var curve: CoolingCurve { draft.curves[index] }
    var pointIndex: Int { min(max(0, selection), curve.points.count - 1) }
    var point: CoolingPoint { curve.points[pointIndex] }
    var editableMode: CoolingMode { draft.mode == .fixed ? .fixed : .curve }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var canDelete: Bool { curve.points.count > 2 }
    var temperature: Double? {
        guard let t = cooling.temperature(draft.source), t.isFinite else { return nil }
        return t
    }

    func preview(_ lane: Int) -> Int {
        let i = linked ? 0 : lane
        if editableMode == .fixed { return draft.fixed[i] }
        return Int(draft.curves[i].rpm(at: sample).rounded())
    }

    private var snapshot: Snapshot {
        Snapshot(profile: draft, lane: lane, selection: pointIndex)
    }

    func syncExternalDraft() {
        if lastDraft != draft {
            gesture = nil
            lastDraft = draft
            undoStack.removeAll()
            redoStack.removeAll()
            selection = pointIndex
        }
    }

    private func record(_ previous: Snapshot) {
        guard previous.profile != draft else { return }
        undoStack.append(previous)
        if undoStack.count > 120 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func restore(_ target: Snapshot) {
        lastDraft = target.profile
        cooling.draft = target.profile
        lane = target.lane
        selection = target.selection
    }

    func beginGesture() {
        syncExternalDraft()
        if gesture == nil { gesture = snapshot }
    }

    func finishGesture() {
        if let previous = gesture {
            gesture = nil
            record(previous)
        }
    }

    func cancelGesture() {
        if let previous = gesture { gesture = nil; restore(previous) }
    }

    func undo() {
        syncExternalDraft()
        finishGesture()
        guard let old = undoStack.popLast() else { return }
        redoStack.append(snapshot)
        restore(old)
    }

    func redo() {
        syncExternalDraft()
        finishGesture()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot)
        restore(next)
    }

    private func change(_ update: (inout CoolingProfile) -> Void) {
        syncExternalDraft()
        let old = snapshot
        var copy = old.profile
        update(&copy)
        if !mayLink { copy.linked = false }
        guard copy != old.profile else { return }
        lastDraft = copy
        cooling.draft = copy
        if gesture == nil { record(old) }
    }

    func selectFan(_ choice: Int?) {
        guard let choice else {
            guard mayLink else { return }
            let i = index
            let range = cooling.range(for: 0, linked: true)
            change {
                $0.linked = true
                $0.curves[0] = $0.curves[i]
                $0.curves[0].normalize(in: range)
                $0.fixed[0] = min(range.upperBound, max(range.lowerBound, $0.fixed[i]))
            }
            lane = 0
            return
        }
        if linked {
            change {
                $0.linked = false
                $0.curves[1] = $0.curves[0]
                $0.fixed[1] = $0.fixed[0]
            }
        }
        lane = choice
        selection = pointIndex
    }

    func chooseMode(_ mode: CoolingMode) { change { $0.mode = mode } }
    func chooseSource(_ source: CoolingSource) { change { $0.source = source } }
    func chooseResponse(_ response: CoolingResponse) { change { $0.response = response } }
    func setFixed(_ value: Int) {
        let i = index
        let adjusted = min(limits.upperBound, max(limits.lowerBound, value))
        change { $0.mode = .fixed; $0.fixed[i] = adjusted }
    }

    private func updateCurve(_ edit: (inout CoolingCurve) -> Void) {
        let i = index, range = limits
        var modified = curve
        edit(&modified)
        modified.normalize(in: range)
        change {
            $0.mode = .curve
            $0.curves[i] = modified
        }
    }

    func mayAdd(at temperature: Double) -> Bool {
        let t = temperature.rounded()
        return (20...110).contains(t) && curve.points.count < 64 &&
            curve.points.allSatisfy { abs($0.temperature - t) >= 1 }
    }

    func add(_ coordinate: CGPoint) {
        guard mayAdd(at: coordinate.x) else { NSSound.beep(); return }
        let t = coordinate.x.rounded()
        let points = curve.points
        let i = points.firstIndex { $0.temperature > t } ?? points.count
        let low = i == 0 ? Double(limits.lowerBound) : points[i - 1].rpm
        let high = i == points.count ? Double(limits.upperBound) : points[i].rpm
        let rpm = min(high, max(low, coordinate.y.rounded()))
        let p = CoolingPoint(temperature: t, rpm: rpm)
        updateCurve { $0.points.insert(p, at: i) }
        selection = i
    }

    func removePoint() {
        guard canDelete else { return }
        let i = pointIndex
        updateCurve { $0.points.remove(at: i) }
        selection = min(i, curve.points.count - 1)
    }

    /// Keep a node and its handles together. Adjacent nodes are never displaced.
    func movePoint(temperature: Double, rpm: Double) {
        let i = pointIndex, p = curve.points
        let minT = i == 0 ? 20 : p[i - 1].temperature + 1
        let maxT = i == p.count - 1 ? 110 : p[i + 1].temperature - 1
        let minR = i == 0 ? Double(limits.lowerBound) : p[i - 1].rpm
        let maxR = i == p.count - 1 ? Double(limits.upperBound) : p[i + 1].rpm
        let t = min(maxT, max(minT, temperature.rounded()))
        let r = min(maxR, max(minR, rpm.rounded()))
        func shifted(_ h: CGPoint) -> CGPoint {
            CGPoint(x: h.x + t - p[i].temperature, y: h.y + r - p[i].rpm)
        }
        updateCurve {
            $0.points[i].temperature = t
            $0.points[i].rpm = r
            $0.points[i].left = p[i].left.map(shifted)
            $0.points[i].right = p[i].right.map(shifted)
        }
    }

    func shape(_ kind: CoolingShape) {
        let i = pointIndex
        updateCurve {
            $0.points[i].kind = kind
            if kind != .bezier {
                $0.points[i].left = nil
                $0.points[i].right = nil
            }
        }
    }

    func linkHandles() {
        let i = pointIndex, p = point
        let pair = curve.handles(at: i)
        beginGesture()
        updateCurve { $0.points[i].linked.toggle() }
        if !p.linked && p.kind == .bezier {
            dragHandle(right: i + 1 < curve.points.count, to: i + 1 < curve.points.count ? pair.right : pair.left, option: false)
        }
        finishGesture()
    }

    func resetHandles(right: Bool? = nil) {
        let i = pointIndex
        updateCurve {
            if right != true || $0.points[i].linked { $0.points[i].left = nil }
            if right != false || $0.points[i].linked { $0.points[i].right = nil }
        }
    }

    func dragHandle(right: Bool, to location: CGPoint, option: Bool) {
        let i = pointIndex, p = point, points = curve.points
        let j = i + (right ? 1 : -1)
        guard points.indices.contains(j) else { return }
        let handles = curve.handles(at: i)
        let sign = right ? 1.0 : -1.0
        let dx = min(abs(points[j].temperature - p.temperature) / 2, max(0.05, (location.x - p.temperature) * sign))
        let dy = min(abs(points[j].rpm - p.rpm), max(0, (location.y - p.rpm) * sign))
        let active = CGPoint(x: p.temperature + dx * sign, y: p.rpm + dy * sign)
        var other = right ? handles.left : handles.right
        let k = i - (right ? 1 : -1)
        if p.linked && !option && points.indices.contains(k) {
            // Use one scalar for both coordinates so a constrained opposite handle
            // stays on the same tangent even next to a plateau or a short segment.
            let sx = abs(points[k].temperature - p.temperature) / (2 * dx)
            let sy = dy == 0 ? Double.infinity : abs(points[k].rpm - p.rpm) / dy
            let scale = min(1, sx, sy)
            other = CGPoint(x: p.temperature - dx * scale * sign, y: p.rpm - dy * scale * sign)
        }
        updateCurve {
            $0.points[i].kind = .bezier
            if !right && $0.points[j].kind == .line { $0.points[j].kind = .bezier }
            $0.points[i].left = i == 0 ? nil : (right ? other : active)
            $0.points[i].right = i == points.count - 1 ? nil : (right ? active : other)
            if option { $0.points[i].linked = false }
        }
    }

    func load(_ profile: CoolingProfile) {
        guard let verified = cooling.validated(profile) else { return }
        change { $0 = verified }
        lane = 0
        selection = min(3, curve.points.count - 1)
    }

    func reset() {
        if let saved = cooling.saved.first(where: { $0.id == draft.id }) {
            load(saved)
        } else {
            let i = FanStrings.presets.firstIndex(of: draft.name) ?? 1
            load(cooling.preset(i))
        }
    }

    func save(name: String, copy: Bool) -> Bool {
        var profile = draft
        profile.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !profile.name.isEmpty else { return false }
        if copy || !cooling.saved.contains(where: { $0.id == profile.id }) { profile.id = UUID() }
        profile.mode = editableMode
        guard let verified = cooling.validated(profile), cooling.save(verified) else { return false }
        load(verified)
        return true
    }

    func openWindow() {
        if let editorWindow {
            editorWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 770),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = tr("风扇曲线编辑器")
        window.isReleasedWhenClosed = false
        window.delegate = self
        let workspace = FanWorkspace(cooling: cooling, editor: self, expanded: true)
            .padding(20).frame(minWidth: 750, minHeight: 555)
        window.contentView = NSHostingView(rootView: workspace)
        window.setContentSize(NSSize(width: 1100, height: 770))
        window.center()
        if let screen = window.screen { window.setFrame(window.frame.intersection(screen.visibleFrame), display: false) }
        editorWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    func closeWindow() { editorWindow?.performClose(nil) }

    func windowWillClose(_ notification: Notification) {
        finishGesture()
        editorWindow = nil
    }
}
