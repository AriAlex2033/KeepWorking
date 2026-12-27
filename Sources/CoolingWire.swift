import Foundation
import Security
import Darwin

/// Local requests contain a profile, a non-persistent test, or an instruction
/// to return to automatic. No command names, paths or SMC fields cross the wire.
enum CoolingCommand: Codable {
    case apply(CoolingProfile)
    case check
    case release
}

enum CoolingReply: UInt8, Codable {
    case probing = 1, responding, tracking, limited, automatic, testPassed
    case rejected, occupied, sensors, refused, stalled, restoreFailed, disconnected, cancelled, authorization
    case modeDenied, targetDenied, recordFailed
    // Append rather than renumbering responses understood by older clients.
    case starting, resuming
    var failed: Bool { (Self.rejected.rawValue...Self.recordFailed.rawValue).contains(rawValue) }
    var key: String {
        switch self {
        case .modeDenied: return "系统未接受手动风扇模式"
        case .targetDenied: return "目标转速写入失败"
        case .recordFailed: return "无法保存风扇恢复记录"
        case .probing: return "正在测试双风扇响应"
        case .starting: return "正在启动风扇"
        case .resuming: return "正在恢复调速"
        case .responding: return "目标已写入，正在核对实测转速"
        case .tracking: return "双风扇实测转速已确认"
        case .limited: return "温度偏高，已提高最低转速"
        case .automatic: return "系统自动"
        case .testPassed: return "双风扇测试通过，已恢复系统自动"
        case .rejected: return "风扇配置无效"
        case .occupied: return "风扇正在由其他工具控制"
        case .sensors: return "读数异常或热压力过高，已停止调速"
        case .refused: return "未能写入或保持目标转速"
        case .stalled: return "实测转速未跟上，已停止调速"
        case .restoreFailed: return "未确认风扇已交回系统"
        case .disconnected: return "风扇辅助程序连接中断"
        case .cancelled: return "已取消调速授权"
        case .authorization: return "请检查风扇辅助程序授权"
        }
    }
}

/// One private Unix-domain connection. The assistant connects to a listener
/// opened before the macOS approval prompt. Neither side accepts network peers.
enum CoolingWire {
    static let pending = "/private/var/run/local.ari.LidStay.Cooling.local.pending"
    static let maxMessage = 64000
    static func directory(_ id: UUID) -> String { "/private/tmp/kw-fans-" + id.uuidString }
    static func address(_ id: UUID) -> String { directory(id) + "/session" }

    static func socketFD() -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fd
    }

    static func prepare(_ fd: Int32, seconds: Int = 5) -> Bool {
        var value: Int32 = 1
        var deadline = timeval(tv_sec: seconds, tv_usec: 0)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&value,socklen_t(MemoryLayout.size(ofValue:value))) == 0
            && setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&deadline,socklen_t(MemoryLayout<timeval>.stride)) == 0
            && setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&deadline,socklen_t(MemoryLayout<timeval>.stride)) == 0
    }

    static func attach(_ fd: Int32, id: UUID, server: Bool) -> Bool {
        var address = sockaddr_un()
        let data = Self.address(id).utf8CString
        guard data.count <= MemoryLayout.size(ofValue:address.sun_path) else { return false }
        let count = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(count)
        withUnsafeMutableBytes(of: &address.sun_path) { dest in
            data.withUnsafeBytes { dest.copyBytes(from:$0) }
        }
        return withUnsafePointer(to:&address) { ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { socket in
                if server { return bind(fd,socket,count) == 0 && listen(fd,1) == 0 }
                return connect(fd,socket,count) == 0
            }
        }
    }

    static func peer(_ fd: Int32, uid: uid_t, pid: pid_t? = nil) -> Bool {
        var user:uid_t=0, group:gid_t=0
        guard getpeereid(fd,&user,&group)==0, user==uid else { return false }
        guard let pid else { return true }
        var value:pid_t=0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&value,&size)==0 && value==pid && pid>1
    }

    static func hostHash(pid: pid_t) -> String? {
        let attrs = [kSecGuestAttributePid as String:NSNumber(value:pid)] as CFDictionary
        var guest:SecCode?, code:SecStaticCode?, info:CFDictionary?
        guard SecCodeCopyGuestWithAttributes(nil,attrs,[],&guest)==errSecSuccess, let guest,
              SecCodeCheckValidity(guest,[],nil)==errSecSuccess,
              SecCodeCopyStaticCode(guest,[],&code)==errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue:kSecCSSigningInformation), &info)==errSecSuccess,
              let values=info as? [String:Any], values[kSecCodeInfoIdentifier as String] as? String == CoolingBridge.client,
              let digest = values[kSecCodeInfoUnique as String] as? Data, digest.count==20 else { return nil }
        return digest.map { String(format:"%02x",$0) }.joined()
    }

    static func send<T: Encodable>(_ value: T, to fd: Int32) -> Bool {
        guard let data = try? JSONEncoder().encode(value), (1...maxMessage).contains(data.count) else { return false }
        var count = UInt32(data.count).bigEndian
        var bytes = withUnsafeBytes(of:&count) { Data($0) }
        bytes.append(data)
        return bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = Darwin.write(fd,raw.baseAddress!.advanced(by:offset),raw.count-offset)
                if sent < 0 && errno==EINTR { continue }
                guard sent>0 else { return false }
                offset += sent
            }
            return true
        }
    }

    static func receive<T: Decodable>(_ type:T.Type, from fd:Int32) -> T? {
        func readExactly(_ n:Int) -> Data? {
            var buffer = Data(count:n)
            let ok = buffer.withUnsafeMutableBytes { dst in
                var offset = 0
                while offset < n {
                    let received = Darwin.read(fd,dst.baseAddress!.advanced(by:offset),n-offset)
                    if received<0 && errno==EINTR { continue }
                    guard received>0 else { return false }
                    offset += received
                }
                return true
            }
            return ok ? buffer : nil
        }
        guard let size = readExactly(4) else { return nil }
        let n = size.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...maxMessage).contains(n), let payload=readExactly(n) else { return nil }
        return try? JSONDecoder().decode(type,from:payload)
    }
}
