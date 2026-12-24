import Foundation

/// Only the most recent hardware sample enters this model. Neither the curve
/// simulator nor target RPM is an input. Speeds are slowed for visual clarity.
struct MascotReading: Equatable {
    let rpm: Int?
    let temperature: Double?
    init(speeds: [Int], cpu: Double?, gpu: Double?) {
        rpm = speeds.filter { (0...20000).contains($0) }.max()
        temperature = [cpu,gpu].compactMap { $0 }.filter { $0.isFinite && (15...120).contains($0) }.max()
    }
    var revolutions: Double {
        guard let rpm, rpm > 0 else { return 0 }
        return 2.3 * (1 - exp(-Double(rpm) / 5100))
    }
    var warmth: Double {
        guard let temperature else { return 0 }
        return min(1,max(0,(temperature-60)/34))
    }
    var drops: Int {
        guard let temperature else { return 0 }
        return [62.0,72,80,88,96].filter { temperature >= $0 }.count
    }
}

struct RotorPhase {
    private(set) var turns = 0.0
    private(set) var speed = 0.0
    private var since = 0.0
    mutating func change(to next: Double, at stamp: Double) {
        turns = phase(at:stamp)
        since = stamp
        speed = max(0,next)
    }
    func phase(at stamp:Double) -> Double {
        (turns + speed * max(0,stamp-since)).truncatingRemainder(dividingBy:1)
    }
}
