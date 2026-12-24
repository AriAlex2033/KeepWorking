import Foundation
import Security

/// Both sides accept only signed peers from the same team. No executable
/// paths, SMC key names or shell arguments are ever part of this protocol.
@objc(KWCoolingChannel)
protocol CoolingChannel {
    func refresh(_ profile: Data, reply: @escaping (Bool) -> Void)
    func releaseFans(reply: @escaping (Bool) -> Void)
}

enum CoolingBridge {
    static let client = "local.ari.LidStay"
    static let daemon = "local.ari.LidStay.Cooling"
    static let service = daemon + ".plist"
    static let team: String? = {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String:Any],
              let team = fields[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: "^[0-9A-Z]{10}$", options: .regularExpression) != nil else { return nil }
        return team
    }()

    static func requirement(for peer: String) -> String? {
        guard let team else { return nil }
        return "anchor apple generic and identifier \"\(peer)\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    }
}

