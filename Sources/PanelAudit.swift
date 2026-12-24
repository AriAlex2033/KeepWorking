import Foundation

/// Query only the system's own lid transitions and the identified panel's
/// power-state messages. Some macOS releases make a synchronous CG transaction
/// hide the entire down/up interval from display reconfiguration callbacks.
/// Failure to read an event is not evidence of uninterrupted backlighting.
enum PanelAudit {
    struct Interval: Equatable {
        var off: Date
        var on: Date?
        var duration: TimeInterval? { on.map { $0.timeIntervalSince(off) } }
    }
    private struct Message: Decodable {
        var timestamp: String
        var eventMessage: String
    }
    private static let closed = "clamshell state:2 sent to IOMFB"
    private static let opened = "clamshell state:1 sent to IOMFB"
    private static let queue = DispatchQueue(label:"local.ari.LidStay.panel-audit",qos:.utility)

    static func measure(_ data:Data, panel:UInt32, close:Date) -> Interval? {
        guard panel != 0, data.count <= 262144 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSXX"
        let decoder = JSONDecoder()
        let prefix = "Display \(panel) set power state "
        let valid = [closed,opened,prefix+"0",prefix+"1"]
        var events: [(Date, String)] = []
        for row in data.split(separator:10) {
            guard let msg = try? decoder.decode(Message.self,from:row),
                  valid.contains(msg.eventMessage),let date = formatter.date(from:msg.timestamp) else { continue }
            events.append((date,msg.eventMessage))
        }
        events.sort { $0.0 < $1.0 }
        guard let index = events.indices.filter({ events[$0].1 == closed }).min(by:{
            abs(events[$0].0.timeIntervalSince(close)) < abs(events[$1].0.timeIntervalSince(close))
        }), abs(events[index].0.timeIntervalSince(close)) < 0.45 else { return nil }
        let edge = events[index].0
        var first: Date?
        for (date,event) in events.dropFirst(index+1) {
            // An opening or the next closure cannot count as successful
            // re-enabling while shut. Ignore unrelated later power changes.
            if event == opened || event == closed || date.timeIntervalSince(edge) > 3 { break }
            if event == prefix+"0", first == nil, date.timeIntervalSince(edge) <= 0.75 { first = date }
            if event == prefix+"1", let first, date > first { return Interval(off:first,on:date) }
        }
        return first.map { Interval(off:$0,on:nil) }
    }

    // Only integer display IDs can reach the predicate. No shell, no sudo, no
    // output files, no text from other processes, no live or continuous scan.
    static func read(panel:UInt32, close:Date) -> Interval? {
        guard panel > 0, !Thread.isMainThread, (0...7200).contains(Date().timeIntervalSince(close)) else { return nil }
        let fm = DateFormatter()
        fm.locale = Locale(identifier:"en_US_POSIX")
        fm.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let prefix = "Display \(panel) set power state "
        let values = [closed,opened,prefix+"0",prefix+"1"].map { "eventMessage == \"\($0)\"" }.joined(separator:" OR ")
        let filter = "process == \"WindowServer\" AND subsystem == \"com.apple.coreanimation\" AND category == \"WindowServer\" AND ("+values+")"
        let child = Process()
        let pipe = Pipe()
        child.executableURL = URL(fileURLWithPath:"/usr/bin/log")
        child.arguments = ["show","--style","ndjson","--start",fm.string(from:close.addingTimeInterval(-1)),
                           "--end",fm.string(from:close.addingTimeInterval(4)),"--predicate",filter]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return nil }
        let timeout = DispatchWorkItem { [weak child] in
            if let child, child.isRunning { child.terminate() }
        }
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+8,execute:timeout)
        defer {
            timeout.cancel()
            try? pipe.fileHandleForReading.close()
            if child.isRunning { child.terminate() }
        }
        var buffer = Data()
        do {
            while let chunk = try pipe.fileHandleForReading.read(upToCount:16384), !chunk.isEmpty {
                guard buffer.count + chunk.count <= 262144 else { return nil }
                buffer.append(chunk)
            }
        } catch { return nil }
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { return nil }
        return measure(buffer,panel:panel,close:close)
    }

    static func schedule(panel:UInt32, close:Date, complete:@escaping (Interval?) -> Void) {
        let delay = max(0,close.addingTimeInterval(4.2).timeIntervalSinceNow)
        queue.asyncAfter(deadline:.now()+delay) {
            let result = read(panel:panel,close:close)
            DispatchQueue.main.async { complete(result) }
        }
    }
}
