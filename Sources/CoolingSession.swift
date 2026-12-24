import Foundation
import Darwin
import CryptoKit

/// Session abstraction is also used by the isolated UI tests. The release
/// daemon uses its existing, independently authenticated XPC protocol.
protocol CoolingSession: AnyObject {
    func authorize(_ completion: @escaping (CoolingReply?) -> Void)
    func transmit(_ command: CoolingCommand, reply: @escaping (CoolingReply) -> Void)
    func invalidate()
}

enum LocalCoolingBuild {
    static var available: Bool {
        #if LOCAL_COOLING || SHARED_CONTROL
        return true
        #else
        return false
        #endif
    }
    static func make() -> CoolingSession? {
        #if SHARED_CONTROL
        return SharedCoolingSession()
        #elseif LOCAL_COOLING
        return AuthorizedCoolingSession()
        #else
        return nil
        #endif
    }
}

#if LOCAL_COOLING
/// Launch only on a manual action. Stage a private copy and compare it to the
/// build-time digest *after* copying. An app update or changed helper cannot
/// replace the executable between verification and execution.
final class AuthorizedCoolingSession: CoolingSession {
    private let uuid = UUID()
    private var process: Process?
    private var listener: DispatchSourceRead?
    private var connected: Int32 = -1
    private var completion: ((CoolingReply?) -> Void)?
    private let io = DispatchQueue(label:"local.ari.LidStay.fanClient",qos:.userInitiated)
    private var directoryCreated = false

    static var helper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/KWCooling")
    }
    static func intact(_ url:URL=helper) -> Bool {
        guard let attrs=try? FileManager.default.attributesOfItem(atPath:url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber, (1...8388608).contains(size.intValue),
              let data=try? Data(contentsOf:url), data.count == size.intValue else { return false }
        return SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() == bundledCoolingSHA256
    }

    static func approvalScript(source:URL, uuid:UUID, hostHash:String) -> String {
        let guarded = """
        set -eu
        umask 077
        [ "$(/usr/bin/id -u)" = 0 ]
        stage=$(/usr/bin/mktemp -d /private/var/run/kwfans.XXXXXXXX)
        bin="$stage/KWCooling"
        trap '/bin/unlink "$bin" 2>/dev/null || true; /bin/rmdir "$stage" 2>/dev/null || true' EXIT
        /bin/dd if=\(CommandText.shellQuote(source.path)) of="$bin" bs=1048576 count=8 2>/dev/null
        sum=$(/usr/bin/shasum -a 256 "$bin")
        [ "${sum%% *}" = '\(bundledCoolingSHA256)' ] || exit 70
        /bin/chmod 500 "$bin"
        /usr/bin/codesign --verify --strict "$bin"
        previous=0
        if [ -f '\(CoolingWire.pending)' ]; then previous=1; fi
        status=0
        "$bin" --session '\(uuid.uuidString)' '\(getuid())' '\(getpid())' \(CommandText.shellQuote(hostHash)) || status=$?
        if [ "$previous" = 0 ] && [ -f '\(CoolingWire.pending)' ]; then "$bin" --recover; fi
        exit "$status"
        """
        let command = "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C /usr/bin/lockf -k -t 0 /private/var/run/local.ari.LidStay.Cooling.local.lock /bin/sh -c " + CommandText.shellQuote(guarded)
        let prompt: String
        switch CommandLine.arguments.dropFirst().first {
        case "--verify-profiles": prompt = "短测固定转速、温控曲线和满速，完成后交还系统。"
        case "--verify-full": prompt = "双风扇会短暂升至满速，测试结束自动交还系统。"
        default: prompt = "本次调速将临时接管双风扇，结束后恢复系统自动。"
        }
        let reason = appName() + " · " + tr(prompt)
        return "with timeout of 31536000 seconds\n do shell script " + CommandText.appleScriptString(command) + " with administrator privileges with prompt " + CommandText.appleScriptString(reason) + "\nend timeout"
    }

    func authorize(_ completion: @escaping (CoolingReply?) -> Void) {
        guard process == nil, getuid() != 0, Self.intact(),
              let identity = CoolingWire.hostHash(pid:getpid()),
              mkdir(CoolingWire.directory(uuid),0o700)==0 else { completion(.authorization); return }
        directoryCreated = true
        self.completion = completion
        let fd = CoolingWire.socketFD()
        guard fd >= 0, fcntl(fd,F_SETFL,O_NONBLOCK)==0, CoolingWire.attach(fd,id:uuid,server:true) else {
            if fd >= 0 { Darwin.close(fd) }
            finish(.disconnected)
            return
        }
        let reader = DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        reader.setCancelHandler { Darwin.close(fd) }
        reader.setEventHandler { [weak self] in
            guard let self, self.completion != nil else { return }
            let handle = accept(fd,nil,nil)
            guard handle >= 0 else { return }
            guard CoolingWire.peer(handle,uid:0), fcntl(handle,F_SETFL,0)==0, CoolingWire.prepare(handle,seconds:6) else {
                Darwin.close(handle)
                return
            }
            self.connected = handle
            self.finish(nil)
        }
        listener = reader
        reader.resume()
        let task = Process(), error = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/osascript")
        task.arguments = ["-e",Self.approvalScript(source:Self.helper,uuid:uuid,hostHash:identity)]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = error
        task.terminationHandler = { [weak self] task in
            let result = String(decoding:error.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            DispatchQueue.main.async {
                guard let self, self.process === task, self.completion != nil else { return }
                let cancelled = result.contains("(-128)") || result.contains("User canceled")
                let locked = result.contains("already locked") || result.contains("Resource temporarily unavailable")
                self.finish(cancelled ? .cancelled : (locked ? .occupied:.authorization))
            }
        }
        process = task
        do { try task.run() } catch { finish(.authorization); return }
        DispatchQueue.main.asyncAfter(deadline:.now()+90) { [weak self] in
            if let self, self.completion != nil { self.finish(.cancelled) }
        }
    }

    private func finish(_ error: CoolingReply?) {
        let callback = completion
        completion = nil
        closeListener()
        callback?(error)
    }
    private func closeListener() {
        listener?.cancel()
        listener = nil
        guard directoryCreated else { return }
        directoryCreated = false
        unlink(CoolingWire.address(uuid))
        rmdir(CoolingWire.directory(uuid))
    }

    func transmit(_ command: CoolingCommand, reply: @escaping (CoolingReply) -> Void) {
        let fd = connected
        guard fd >= 0 else { reply(.disconnected); return }
        io.async {
            var value:CoolingReply = .disconnected
            if CoolingWire.send(command,to:fd), let answer = CoolingWire.receive(CoolingReply.self,from:fd) { value=answer }
            let result = value
            DispatchQueue.main.async { reply(result) }
        }
    }
    func invalidate() {
        completion = nil
        closeListener()
        if connected >= 0 {
            let fd = connected
            connected = -1
            Darwin.shutdown(fd,SHUT_RDWR)
            io.async { Darwin.close(fd) }
        } else if let task = process, task.isRunning {
            task.terminate()
        }
        process = nil
    }
    deinit { invalidate() }
}
#endif
