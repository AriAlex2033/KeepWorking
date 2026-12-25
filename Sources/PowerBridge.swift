import Foundation
import Security

/// Only the authenticated connection owns its session. The client supplies
/// neither commands, paths, process IDs, settings nor an "original" value.
@objc(KWPowerChannel)
protocol PowerChannel {
    func begin(reply: @escaping (Int, Bool) -> Void)
    func renew(reply: @escaping (Bool) -> Void)
    func end(reply: @escaping (Int) -> Void)
    func recover(reply: @escaping (Int) -> Void)
    func prepareRemoval(reply: @escaping (Bool) -> Void)
    #if SHARED_CONTROL
    func handshake(reply: @escaping (Int) -> Void)
    func regulate(_ request:Data, reply:@escaping (Int) -> Void)
    #endif
}

enum PowerReply: Int, Error {
    case ok, busy, invalidRecord, unverified, failed

    var key: String {
        switch self {
        case .busy: return "已有会话正在运行"
        case .invalidRecord: return "恢复记录未通过安全检查"
        case .unverified: return "睡眠原值未通过验证"
        default: return "未能完成睡眠设置操作"
        }
    }
}

enum PowerBridge {
    static let client = "local.ari.LidStay"
    #if SHARED_CONTROL
    static let daemon = client + ".Control"
    static let program = "KWControl"
    // v2 includes the mode-3 fan handoff. The v1 handshake and two-lease
    // removal reservation remain callable for an in-place helper upgrade.
    static let protocolVersion = 7
    #else
    static let daemon = client + ".Power"
    static let program = "KWPower"
    #endif
    static let plist = daemon + ".plist"
    static let path = "/Library/Application Support/" + client
    enum Signature: Equatable {
        case local, invalid, verified(String)
    }

    // Both the caller and the listener enforce the peer's Developer ID,
    // bundle identifier and team on the XPC connection, never a reusable PID.
    static func requirement(_ identifier: String, team: String) -> String? {
        guard identifier == client || identifier == daemon,
              team.utf8.count == 10, team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    }

    static func identity(_ identifier: String) -> Signature {
        var code: SecCode?, binary: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &binary) == errSecSuccess, let binary,
              SecCodeCopySigningInformation(binary, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any],
              fields[kSecCodeInfoIdentifier as String] as? String == identifier,
              let flags = fields[kSecCodeInfoFlags as String] as? NSNumber else { return .invalid }
        if flags.uint32Value & SecCodeSignatureFlags.adhoc.rawValue != 0 { return .local }
        var parsed: SecRequirement?
        guard let team = fields[kSecCodeInfoTeamIdentifier as String] as? String,
              let own = requirement(identifier, team: team),
              SecRequirementCreateWithString(own as CFString, [], &parsed) == errSecSuccess, let parsed,
              SecCodeCheckValidity(code, .noNetworkAccess, parsed) == errSecSuccess
        else { return .invalid }
        return .verified(team)
    }
}
