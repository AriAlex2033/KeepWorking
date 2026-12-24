import AppKit
import SwiftUI

/// A first-responder chart keeps keyboard commands local to the editor. AppKit also
/// delivers precise double clicks, Option drags and native context menus on macOS 13.
struct FanChart: NSViewRepresentable {
    @ObservedObject var editor: FanEditor
    @ObservedObject var cooling: CoolingController
    let editPoint: () -> Void
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> FanGraphView { FanGraphView() }

    func updateNSView(_ view: FanGraphView, context: Context) {
        view.editor = editor
        view.editPoint = editPoint
        view.dark = scheme == .dark
        view.needsDisplay = true
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityLabel(tr("温控曲线"))
        view.setAccessibilityValue("\(tr("节点")) \(editor.pointIndex + 1), \(Int(editor.point.temperature))°C, \(Int(editor.point.rpm)) RPM")
    }
}

final class FanGraphView: NSView {
    weak var editor: FanEditor?
    var editPoint: (() -> Void)?
    var dark = false
    private enum Hit { case node(Int), handle(Bool), blank }
    private var dragging: Hit?
    private var offset = CGPoint.zero
    private var contextPoint = CGPoint.zero
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var plot: CGRect {
        CGRect(x: 51, y: 35, width: max(1, bounds.width - 77), height: max(1, bounds.height - 64))
    }
    private var limits: ClosedRange<Int> { editor?.limits ?? 0...1 }
    private var rpmSpan: Double { max(1, Double(limits.upperBound - limits.lowerBound)) }
    private var accent: NSColor {
        dark ? NSColor(srgbRed: 0.26, green: 0.88, blue: 0.74, alpha: 1)
             : NSColor(srgbRed: 0, green: 0.62, blue: 0.51, alpha: 1)
    }
    private var ink: NSColor { dark ? .white : NSColor(srgbRed: 0.12, green: 0.23, blue: 0.27, alpha: 1) }
    private var paper: NSColor { dark ? NSColor(srgbRed: 0.11, green: 0.19, blue: 0.24, alpha: 1) : .white }

    private func x(_ temperature: Double) -> CGFloat {
        plot.minX + (temperature - 20) / 90 * plot.width
    }
    private func y(_ rpm: Double) -> CGFloat {
        plot.maxY - (rpm - Double(limits.lowerBound)) / rpmSpan * plot.height
    }
    private func screen(_ p: CoolingPoint) -> CGPoint { CGPoint(x: x(p.temperature), y: y(p.rpm)) }
    private func screen(_ handle: CGPoint) -> CGPoint { CGPoint(x: x(handle.x), y: y(handle.y)) }
    private func data(_ pos: CGPoint) -> CGPoint {
        let temperature = 20 + 90 * (pos.x - plot.minX) / plot.width
        let rpm = Double(limits.lowerBound) + (plot.maxY - pos.y) / plot.height * rpmSpan
        return CGPoint(x: min(110, max(20, temperature)), y: rpm)
    }

    private func line(_ a: CGPoint, _ b: CGPoint, _ color: NSColor, width: CGFloat = 1, dashed: Bool = false) {
        let path = NSBezierPath()
        path.move(to: a)
        path.line(to: b)
        if dashed { path.setLineDash([4, 4], count: 2, phase: 0) }
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private func dot(_ center: CGPoint, _ r: CGFloat, _ fill: NSColor, ring: NSColor? = nil) {
        let circle = NSBezierPath(ovalIn: CGRect(x: center.x - r, y: center.y - r, width: 2*r, height: 2*r))
        fill.setFill()
        circle.fill()
        if let ring {
            circle.lineWidth = 2
            ring.setStroke()
            circle.stroke()
        }
    }

    @discardableResult
    private func caption(_ text: String, _ color: NSColor, around point: CGPoint,
                         fill: NSColor? = nil, anchor: CGFloat = 0.5) -> CGRect {
        let font = NSFont.monospacedDigitSystemFont(ofSize: fill == nil ? 11 : 11.5,
                                                    weight: fill == nil ? .regular : .semibold)
        let str = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = str.size()
        let x = min(bounds.maxX - size.width - 10, max(9, point.x - size.width * anchor))
        let y = min(bounds.maxY - size.height - 5, max(5, point.y - size.height/2))
        let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
        let box = rect.insetBy(dx: -8, dy: -4)
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        }
        str.draw(in: rect)
        return box
    }

    private func grid() {
        let gridColor = ink.withAlphaComponent(0.12)
        let label = ink.withAlphaComponent(0.72)
        let verticalSteps = plot.height > 330 ? 8 : (plot.height > 160 ? 5 : 3)
        for n in 0...verticalSteps {
            let value = Double(limits.lowerBound) + rpmSpan * Double(n) / Double(verticalSteps)
            let row = y(value)
            line(CGPoint(x: plot.minX, y: row), CGPoint(x: plot.maxX, y: row), gridColor, dashed: n != 0)
            caption(FanStrings.rpm(Int(value.rounded())), label,
                    around: CGPoint(x: plot.minX - 9, y: row), anchor: 1)
        }
        for n in 0...9 {
            let t = 20 + 10 * n
            let column = x(Double(t))
            line(CGPoint(x: column, y: plot.minY), CGPoint(x: column, y: plot.maxY), gridColor, dashed: n != 0)
            if plot.width >= 480 || n % 2 == 0 || n == 9 {
                caption("\(t)°C", label, around: CGPoint(x: column, y: plot.maxY + 17))
            }
        }
    }

    private func chartLine(_ curve: CoolingCurve) {
        guard let cg = NSGraphicsContext.current?.cgContext, let first = curve.points.first,
              let last = curve.points.last else { return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: plot.minX, y: y(first.rpm)))
        path.addLine(to: screen(first))
        for i in curve.points.indices.dropFirst() {
            let end = screen(curve.points[i])
            if curve.points[i - 1].kind == .line {
                path.addLine(to: end)
            } else {
                path.addCurve(to: end, control1: screen(curve.handles(at: i - 1).right),
                              control2: screen(curve.handles(at: i).left))
            }
        }
        path.addLine(to: CGPoint(x: plot.maxX, y: y(last.rpm)))
        cg.saveGState()
        cg.addPath(path)
        cg.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        cg.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        cg.closePath()
        cg.clip()
        NSGradient(starting: accent.withAlphaComponent(0.19), ending: accent.withAlphaComponent(0.025))?
            .draw(in: plot, angle: 90)
        cg.restoreGState()

        // Draw the precise cubic path used by the profile, including nearly-vertical tangents.
        cg.saveGState()
        cg.setLineWidth(3.4)
        cg.setLineJoin(.round)
        cg.setLineCap(.round)
        cg.addPath(path)
        cg.replacePathWithStrokedPath()
        cg.clip()
        NSGradient(starting: accent, ending: .systemOrange)?
            .draw(from: CGPoint(x: x(68), y: 0), to: CGPoint(x: x(100), y: 0),
                  options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
        cg.restoreGState()
    }

    private func markers(_ editor: FanEditor, _ selected: CGPoint) -> [CGRect] {
        var used: [CGRect] = []
        if let t = editor.temperature, (20...110).contains(t) {
            let blue = NSColor.systemBlue
            let current = CGPoint(x: x(t), y: y(editor.curve.rpm(at: t)))
            line(CGPoint(x: current.x, y: plot.minY), CGPoint(x: current.x, y: plot.maxY),
                 blue, width: 1.25, dashed: true)
            dot(current, 10, blue.withAlphaComponent(0.16))
            dot(current, 5, blue, ring: paper)
            used.append(caption("\(Int(t.rounded()))°C", .white,
                                around: CGPoint(x: current.x, y: plot.minY - 22), fill: blue))
        }
        let sample = CGPoint(x: x(editor.sample), y: y(editor.curve.rpm(at: editor.sample)))
        line(sample, CGPoint(x: sample.x, y: plot.maxY), accent, width: 1.25, dashed: true)
        dot(sample, 4.5, paper, ring: accent)
        var tag = CGPoint(x: sample.x, y: sample.y - 30)
        if tag.y < plot.minY + 15 { tag.y = sample.y + 30 }
        let box = CGRect(x: tag.x - 53, y: tag.y - 12, width: 106, height: 24)
        if !box.insetBy(dx: -10, dy: -10).contains(selected) && !used.contains(where: { $0.intersects(box) }) {
            let color = dark ? NSColor(srgbRed: 0.09, green: 0.30, blue: 0.32, alpha: 1)
                             : NSColor(srgbRed: 0.86, green: 0.97, blue: 0.93, alpha: 1)
            used.append(caption("\(tr("模拟")) \(Int(editor.sample))°C", ink, around: tag, fill: color))
        }
        return used
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let editor, !editor.curve.points.isEmpty, bounds.width > 150, bounds.height > 90 else { return }
        grid()
        chartLine(editor.curve)
        let center = screen(editor.point)
        let used = markers(editor, center)
        let handles = visibleHandles(editor)
        let violet = dark ? NSColor.systemPurple.blended(withFraction: 0.35, of: .white) ?? .systemPurple
                          : NSColor(srgbRed: 0.44, green: 0.36, blue: 0.88, alpha: 1)
        for (_, handle) in handles { line(center, handle, violet, width: 1.7) }
        for (i, p) in editor.curve.points.enumerated() where i != editor.pointIndex {
            let shade = NSColor.systemOrange.withAlphaComponent(1)
            let portion = min(1, max(0, (p.temperature - 68) / 32))
            dot(screen(p), 5.1, paper, ring: accent.blended(withFraction: portion, of: shade) ?? accent)
        }
        for (_, handle) in handles { dot(handle, 5.7, paper, ring: violet) }
        dot(center, 16, accent.withAlphaComponent(0.18))
        dot(center, 9.3, paper, ring: accent)
        dot(center, 5.5, accent)

        let selected = "\(Int(editor.point.temperature.rounded()))°C · \(FanStrings.rpm(Int(editor.point.rpm.rounded()))) RPM"
        let candidates = [CGPoint(x: center.x, y: center.y - 55), CGPoint(x: center.x, y: center.y + 55),
                          CGPoint(x: center.x - 120, y: center.y), CGPoint(x: center.x + 120, y: center.y)]
        let tag = candidates.first { position in
            let rect = CGRect(x: position.x - 75, y: position.y - 18, width: 150, height: 36)
            return position.y > 15 && position.y < plot.maxY - 10 && position.x > 30 &&
                position.x < bounds.width - 20 && !used.contains(where: { $0.intersects(rect) }) &&
                !handles.contains(where: { rect.contains($0.1) }) &&
                !editor.curve.points.contains(where: { rect.contains(screen($0)) })
        }
        if let tag {
            caption(selected, .white, around: tag,
                    fill: NSColor(srgbRed: 0.07, green: 0.23, blue: 0.25, alpha: 0.96))
        }
    }

    private func visibleHandles(_ editor: FanEditor) -> [(Bool, CGPoint)] {
        let pair = editor.curve.handles(at: editor.pointIndex)
        var result: [(Bool, CGPoint)] = []
        guard editor.point.kind != .line else { return result }
        if editor.pointIndex > 0 { result.append((false, screen(pair.left))) }
        if editor.pointIndex + 1 < editor.curve.points.count { result.append((true, screen(pair.right))) }
        return result
    }

    private func hit(_ p: CGPoint, _ editor: FanEditor) -> Hit {
        func distance(_ b: CGPoint) -> CGFloat { hypot(p.x - b.x, p.y - b.y) }
        var result = Hit.blank
        var nearest: CGFloat = 11
        for (i, node) in editor.curve.points.enumerated() {
            let d = distance(screen(node))
            if d < nearest { nearest = d; result = .node(i) }
        }
        for (right, handle) in visibleHandles(editor) {
            let d = distance(handle)
            if d < nearest { nearest = d; result = .handle(right) }
        }
        return result
    }

    override func mouseDown(with event: NSEvent) {
        guard let editor else { return }
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        let target = hit(location, editor)
        let origin: CGPoint
        switch target {
        case .node(let index):
            editor.selection = index
            if event.clickCount == 2 { editPoint?(); return }
            origin = screen(editor.point)
        case .handle(let right):
            if event.clickCount == 2 { editor.resetHandles(right: right); return }
            let handles = editor.curve.handles(at: editor.pointIndex)
            origin = screen(right ? handles.right : handles.left)
        case .blank:
            if event.clickCount == 2 && plot.contains(location) { editor.add(data(location)) }
            return
        }
        offset = CGPoint(x: origin.x - location.x, y: origin.y - location.y)
        dragging = target
        editor.beginGesture()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let editor, let dragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        let coordinate = data(CGPoint(x: p.x + offset.x, y: p.y + offset.y))
        switch dragging {
        case .node: editor.movePoint(temperature: coordinate.x, rpm: coordinate.y)
        case .handle(let right): editor.dragHandle(right: right, to: coordinate, option: event.modifierFlags.contains(.option))
        case .blank: break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if dragging != nil { editor?.finishGesture(); dragging = nil }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && dragging != nil { editor?.finishGesture(); dragging = nil }
        super.viewWillMove(toWindow: newWindow)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, let editor, event.modifierFlags.contains(.command),
           !event.modifierFlags.contains(.option), !event.modifierFlags.contains(.control),
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            if event.modifierFlags.contains(.shift) { editor.redo() } else { editor.undo() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let editor, event.modifierFlags.intersection([.control, .command, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let step = event.modifierFlags.contains(.shift) ? 5.0 : 1.0
        let p = editor.point
        switch event.keyCode {
        case 123: editor.movePoint(temperature: p.temperature - step, rpm: p.rpm)
        case 124: editor.movePoint(temperature: p.temperature + step, rpm: p.rpm)
        case 125: editor.movePoint(temperature: p.temperature, rpm: p.rpm - step * 50)
        case 126: editor.movePoint(temperature: p.temperature, rpm: p.rpm + step * 50)
        case 51, 117: editor.removePoint()
        case 36, 76: editPoint?()
        case 53: editor.cancelGesture(); dragging = nil; window?.makeFirstResponder(nil)
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let editor else { return nil }
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Int, enabled: Bool = true, selected: Bool = false) {
            let item = NSMenuItem(title: title, action: #selector(performMenu(_:)), keyEquivalent: "")
            item.tag = action
            item.target = self
            item.isEnabled = enabled
            item.state = selected ? .on : .off
            menu.addItem(item)
        }
        switch hit(location, editor) {
        case .blank:
            contextPoint = data(location)
            add(tr("添加节点"), 0, enabled: plot.contains(location) && editor.mayAdd(at: contextPoint.x))
        case .node(let index): editor.selection = index
        case .handle: break
        }
        add(tr("编辑节点"), 1)
        add(tr("删除节点"), 2, enabled: editor.canDelete)
        menu.addItem(.separator())
        for (i, shape) in CoolingShape.allCases.enumerated() {
            add(FanStrings.shape(shape), 20 + i, selected: editor.point.kind == shape)
        }
        add(tr("联动拉杆"), 3, enabled: editor.point.kind != .line, selected: editor.point.linked)
        add(tr("重置拉杆"), 4, enabled: editor.point.kind == .bezier)
        menu.addItem(.separator())
        add(tr("撤销"), 5, enabled: editor.canUndo)
        add(tr("重做"), 6, enabled: editor.canRedo)
        return menu
    }

    @objc private func performMenu(_ item: NSMenuItem) {
        guard let editor else { return }
        switch item.tag {
        case 0: editor.add(contextPoint)
        case 1: editPoint?()
        case 2: editor.removePoint()
        case 3: editor.linkHandles()
        case 4: editor.resetHandles()
        case 5: editor.undo()
        case 6: editor.redo()
        default:
            if CoolingShape.allCases.indices.contains(item.tag - 20) {
                editor.shape(CoolingShape.allCases[item.tag - 20])
            }
        }
    }
}
