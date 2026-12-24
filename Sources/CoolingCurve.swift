import Foundation
import CoreGraphics

enum CoolingMode: String, Codable, CaseIterable { case automatic, full, fixed, curve }
enum CoolingShape: String, Codable, CaseIterable { case line, smooth, bezier }
enum CoolingSource: String, Codable, CaseIterable { case hotspot, cpu, gpu, average }
enum CoolingResponse: String, Codable, CaseIterable {
    case fast, balanced, gentle

    /// Rising temperatures take effect immediately. Slow only downward commands.
    func limitingDrop(from previous: Int, to target: Int, over seconds: Double) -> Int {
        guard target < previous else { return target }
        let rate: Double
        switch self { case .fast: rate = 350; case .balanced: rate = 180; case .gentle: rate = 90 }
        return max(target, previous - Int(rate * min(5, max(0, seconds))))
    }
}

struct CoolingPoint: Codable, Identifiable, Equatable {
    var id = UUID()
    var temperature: Double
    var rpm: Double
    var kind: CoolingShape = .smooth
    /// Coordinates in °C / RPM, never display pixels. Nil indicates automatic placement.
    var left: CGPoint?
    var right: CGPoint?
    var linked = true

    fileprivate var position: CGPoint { CGPoint(x: temperature, y: rpm) }
    fileprivate var finite: Bool {
        temperature.isFinite && rpm.isFinite &&
        [left, right].compactMap({ $0 }).allSatisfy { $0.x.isFinite && $0.y.isFinite }
    }
}

struct CoolingCurve: Codable, Equatable {
    var points: [CoolingPoint] = []
    static let domain = 20.0...110.0

    /// Clamp even imported handles to a region where x is single-valued and
    /// y stays monotone between each pair of adjacent nodes.
    mutating func normalize(in range: ClosedRange<Int>) {
        points = Array(points.prefix(64)).filter(\.finite).sorted { $0.temperature < $1.temperature }
        if points.count < 2 {
            points = [CoolingPoint(temperature: 40, rpm: Double(range.lowerBound)),
                      CoolingPoint(temperature: 90, rpm: Double(range.upperBound))]
        }
        var ids = Set<UUID>()
        var lower = Self.domain.lowerBound
        for i in points.indices {
            let upper = Self.domain.upperBound - Double(points.count - 1 - i)
            points[i].temperature = min(upper, max(lower, points[i].temperature))
            lower = points[i].temperature + 1
            points[i].rpm = max(Double(range.lowerBound), min(Double(range.upperBound), points[i].rpm))
            if !ids.insert(points[i].id).inserted { points[i].id = UUID() }
        }
        for i in points.indices where points[i].left != nil || points[i].right != nil {
            let h = handles(at: i)
            if points[i].left != nil { points[i].left = i == 0 ? nil : h.left }
            if points[i].right != nil { points[i].right = i == points.count - 1 ? nil : h.right }
        }
    }

    /// Shape-preserving cubic Hermite tangent. At a local extremum, flatten
    /// the tangent. On a ramp the adjoining slopes share a harmonic mean.
    private func slope(_ i: Int) -> Double {
        guard points.count > 1 else { return 0 }
        func interval(_ i: Int) -> Double { max(0.001, points[i + 1].temperature - points[i].temperature) }
        func secant(_ i: Int) -> Double { (points[i + 1].rpm - points[i].rpm) / interval(i) }
        if i == 0 { return secant(0) }
        if i == points.count - 1 { return secant(i - 1) }
        let a = secant(i - 1), b = secant(i)
        guard a * b > 0 else { return 0 }
        let x = 2 * interval(i) + interval(i - 1), y = interval(i) + 2 * interval(i - 1)
        return (x + y) / (x / a + y / b)
    }

    func handles(at index: Int) -> (left: CGPoint, right: CGPoint) {
        guard points.indices.contains(index) else { return (.zero, .zero) }
        let p = points[index]
        func handle(_ step: Int) -> CGPoint {
            let j = index + step
            guard points.indices.contains(j) else { return p.position }
            let other = points[j]
            let dx = other.temperature - p.temperature
            if p.kind == .bezier, let raw = step < 0 ? p.left : p.right, raw.x.isFinite, raw.y.isFinite {
                let x = p.temperature + dx / 2
                return CGPoint(x: max(min(x, p.temperature), min(max(x, p.temperature), raw.x)),
                               y: max(min(p.rpm, other.rpm), min(max(p.rpm, other.rpm), raw.y)))
            }
            let dy = p.kind == .line ? other.rpm - p.rpm : slope(index) * dx
            return CGPoint(x: p.temperature + dx / 3, y: p.rpm + dy / 3)
        }
        return (handle(-1), handle(1))
    }

    func rpm(at temperature: Double) -> Double {
        guard temperature.isFinite, let first = points.first, let last = points.last else { return 0 }
        if temperature <= first.temperature { return first.rpm }
        guard let j = points.firstIndex(where: { $0.temperature >= temperature }), j > 0 else { return last.rpm }
        let a = points[j - 1], b = points[j]
        if temperature == b.temperature { return b.rpm }
        guard b.temperature > a.temperature else { return a.rpm }
        if a.kind == .line {
            return a.rpm + (b.rpm - a.rpm) * (temperature - a.temperature) / (b.temperature - a.temperature)
        }
        let c = handles(at: j - 1).right, d = handles(at: j).left
        func cubic(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ t: Double) -> Double {
            let s = 1 - t
            return s*s*s*a + 3*s*s*t*b + 3*s*t*t*c + t*t*t*d
        }
        // X is also cubic on edited segments; solving for the parameter is
        // essential to make the simulated RPM match the curve that is drawn.
        var lo = 0.0, hi = 1.0
        for _ in 0..<30 {
            let t = (lo + hi) / 2
            if cubic(a.temperature, c.x, d.x, b.temperature, t) < temperature { lo = t } else { hi = t }
        }
        return max(min(a.rpm,b.rpm), min(max(a.rpm,b.rpm), cubic(a.rpm,c.y,d.y,b.rpm,(lo+hi)/2)))
    }

    static let presetValues = [
        [0,10,25,50,80,100], [10,20,40,65,90,100], [20,35,55,80,100,100],
        [25,40,65,90,100,100], [40,60,80,100,100,100]
    ]
    static let names = ["安静", "均衡", "持续干活", "视频创作", "极限散热"]
    static func preset(_ index: Int, in range: ClosedRange<Int>) -> Self {
        let row = presetValues[presetValues.indices.contains(index) ? index : 1]
        let span = Double(range.upperBound - range.lowerBound)
        return CoolingCurve(points: row.enumerated().map { i, percent in
            CoolingPoint(temperature: Double(40 + 10*i),
                         rpm: Double(range.lowerBound) + (span * Double(percent) / 100).rounded())
        })
    }
}

struct CoolingProfile: Codable, Equatable, Identifiable {
    static let simulation = 1200...6000
    var id = UUID()
    var name = "均衡"
    var linked = true
    var source: CoolingSource = .hotspot
    var response: CoolingResponse = .balanced
    var mode: CoolingMode = .curve
    var fixed = [2400, 2400]
    var curves = [CoolingCurve.preset(1, in: simulation), CoolingCurve.preset(1, in: simulation)]

    /// Input validation precedes adaptation to a new Mac. Never truncate a
    /// malformed file to a silently different set of fans or curve nodes.
    var wellFormed: Bool {
        guard fixed.count == 2, curves.count == 2,
              fixed.allSatisfy({ (0...20000).contains($0) }),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 512 else { return false }
        return curves.allSatisfy { curve in
            let pts = curve.points
            guard (2...64).contains(pts.count), Set(pts.map(\.id)).count == pts.count else { return false }
            return pts.enumerated().allSatisfy { i, p in
                p.finite && CoolingCurve.domain.contains(p.temperature) && (0...20000).contains(p.rpm)
                    && (i == 0 || (p.temperature - pts[i - 1].temperature >= 0.999999 && p.rpm >= pts[i - 1].rpm))
            }
        }
    }

    static func shared(_ ranges: [ClosedRange<Int>]) -> ClosedRange<Int>? {
        guard let lo = ranges.map(\.lowerBound).max(), let hi = ranges.map(\.upperBound).min(),
              hi > lo else { return nil }
        return lo...hi
    }

    mutating func adapt(to ranges: [ClosedRange<Int>]) {
        guard !ranges.isEmpty, wellFormed else { return }
        let common = Self.shared(ranges)
        if common == nil { linked = false }
        for i in 0..<2 {
            let range = linked ? (common ?? ranges[0]) : ranges[min(i, ranges.count - 1)]
            fixed[i] = min(range.upperBound, max(range.lowerBound, fixed[i]))
            curves[i].normalize(in: range)
        }
    }

    func requested(at temperature: Double, ranges: [ClosedRange<Int>]) -> [Int]? {
        guard temperature.isFinite, wellFormed, !ranges.isEmpty, ranges.count <= 2,
              ranges.allSatisfy({ $0.lowerBound > 0 && $0.upperBound <= 20000 }),
              mode != .automatic else { return nil }
        if mode == .full { return ranges.map(\.upperBound) }
        let common = Self.shared(ranges)
        if linked && common == nil { return nil }
        return ranges.enumerated().map { i, range in
            let k = linked ? 0 : i
            let dst = linked ? (common ?? range) : range
            let rpm = mode == .fixed ? fixed[k] : Int(curves[k].rpm(at: temperature).rounded())
            return min(dst.upperBound, max(dst.lowerBound, rpm))
        }
    }
}
