import Foundation
/// Compare the read-only probe results with a private report from the physical bench.
/// No samples are copied from simulation and this tool never talks to the controller.
struct Qualification: Decodable {
    let model, build: String
    let fans: [Lane]
    let witnessedReturnAfterSleep, witnessedReturnAfterCrash: Bool
    struct Lane: Decodable {
        let minimum, maximum, modeBefore, modeDuring, modeAfter: Int
        let requested, targets, measured: [Int]
        let restored: Bool
        var valid: Bool {
            guard minimum > 0, maximum <= 20000, maximum > minimum,
                  modeBefore == 0, modeDuring == 1, modeAfter == 0, restored,
                  requested.count >= 3, targets == requested, measured.count == targets.count,
                  requested.contains(maximum), Set(requested).count >= 3 else { return false }
            return zip(targets,measured).allSatisfy { set,rotor in
                (minimum...maximum).contains(set) && rotor > 0 && rotor <= 20000 &&
                abs(rotor-set) <= max(100,set/12)
            }
        }
    }
    var valid: Bool {
        model.range(of:"^Mac[0-9]{1,3},[0-9]{1,3}$",options:.regularExpression) != nil
        && build.range(of:"^[0-9]{2}[A-Z][0-9]{1,5}[a-z]?$",options:.regularExpression) != nil
        && witnessedReturnAfterSleep && witnessedReturnAfterCrash
        && (1...2).contains(fans.count) && fans.allSatisfy(\.valid)
    }
}
@main enum VerifyReports {
    static func main() throws {
        let urls = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath:$0) }
        var valid = [String]()
        for url in urls {
            let data = try Data(contentsOf:url)
            guard data.count <= 65536 else { throw CocoaError(.fileReadTooLarge) }
            let report = try JSONDecoder().decode(Qualification.self,from:data)
            guard report.valid else { throw CocoaError(.fileReadCorruptFile) }
            let limits = report.fans.map { "\($0.minimum)...\($0.maximum)" }.joined(separator:",")
            valid.append(".init(model:\"\(report.model)\",build:\"\(report.build)\",limits:[\(limits)])")
        }
        print("extension CoolingCapability { static let qualified: [VerifiedBoard] = ["+valid.joined(separator:",")+"] }")
    }
}
