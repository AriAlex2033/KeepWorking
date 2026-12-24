import Foundation

/// Test executable only. A parent supplies a simulated system disposition on
/// stdin. No app preferences, installed service, SMAppService registrations,
/// power settings, login items, administrator dialogs or actual fans are used.
/// A fresh process per run rules out accidental reuse of in-memory UI state.
func exerciseRelaunch(_ record:PowerRecord) throws {
    if CommandLine.arguments.dropFirst() == ["--simulated-client"] {
        let prior = readLine()
        require(prior == "first" || prior == "approved" || prior == "revoked")
        var disposition:PowerHelperState = prior == "first" ? .unregistered : prior == "approved" ? .enabled:.needsApproval
        var enrolled=0, settings=0, starts=0, tests=0, opens=0
        let listener=NSXPCListener.anonymous()
        let server=TestListener()
        listener.delegate=server
        listener.resume()
        defer {listener.invalidate()}
        let marker=PowerRegistration(status:{disposition},register:{
            require(prior == "first" && enrolled==0)
            enrolled+=1
            disposition = .needsApproval
        },unregister:{ require(false) })
        let service=SharedControl(registration:marker,connect:{ lost in
            require(disposition == .enabled)
            opens += 1
            return AnonymousLink(endpoint:listener.endpoint,lost:lost)
        },reveal:{ settings+=1 })
        service.refresh()
        require(!service.isWaiting && enrolled==0 && settings==0 && opens==0)
        let guardian=service.guardian(record:record)
        if prior == "revoked" {
            var refused=false
            try guardian.start(recover:false,allowRegistration:false) {
                if case .error = $0 { refused=true }
            }
            require(refused && !guardian.ownsActiveSession)
            let client=SharedCoolingSession(service:service)
            var denied=false
            client.authorize { denied = $0 == .authorization }
            require(denied && settings==0 && enrolled==0 && opens==0)
        } else {
            for cycle in 1...3 {
                var ended=false, connected=false
                let fan=SharedCoolingSession(service:service)
                func startPower() {
                    starts+=1
                    do {
                        try guardian.start(recover:false,allowRegistration:false) {
                            if case .finished = $0 { ended=true } else {require(false)}
                        }
                    } catch { require(false) }
                }
                func startFans() {
                    tests+=1
                    fan.authorize { error in require(error==nil); connected=true }
                }
                if service.request(.awake,resume:startPower) == .enabled { startPower() }
                if service.request(.fan,resume:startFans) == .enabled { startFans() }
                if cycle==1 && prior=="first" {
                    require(enrolled==1 && settings==1 && service.waiting.count==2)
                    require(opens==0 && starts==0 && tests==0)
                    // The real 650 ms watcher must deliver the two actions.
                    // No direct call to refresh after this transition.
                    disposition = .enabled
                }
                awaitResult { guardian.ownsActiveSession && connected }
                require(starts==cycle && tests==cycle && !service.isWaiting)
                var response:CoolingReply?
                fan.transmit(.check) { response=$0 }
                awaitResult { response == .testPassed }
                response=nil
                fan.transmit(.apply(CoolingProfile())) { response=$0 }
                awaitResult { response == .tracking }
                try guardian.heartbeat()
                if cycle % 2 == 0 {
                    try guardian.requestStop()
                    awaitResult {ended}
                }
                fan.transmit(.release) { response=$0 }
                awaitResult { response == .automatic }
                fan.invalidate()
                if cycle % 2 == 1 {
                    require(guardian.ownsActiveSession)
                    try guardian.requestStop()
                    awaitResult {ended}
                }
                require(!guardian.running && !guardian.pending)
            }
            require(enrolled==(prior=="first" ? 1:0) && settings==enrolled)
            require(opens==6 && tests==3 && starts==3)
        }
        print("SIMULATED",getpid(),prior!,enrolled,settings,starts,tests,opens)
        return
    }

    var pids=Set<String>()
    for initial in ["first","approved","approved","revoked"] {
        let process=Process()
        let input=Pipe(), output=Pipe()
        process.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL
        process.arguments=["--simulated-client"]
        process.standardInput=input
        process.standardOutput=output
        try process.run()
        input.fileHandleForWriting.write(Data((initial+"\n").utf8))
        input.fileHandleForWriting.closeFile()
        let report=String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        process.waitUntilExit()
        print(report)
        require(process.terminationStatus==0)
        let parts=report.split(separator:" ").map(String.init)
        require(parts.count==8 && parts[0]=="SIMULATED" && parts[2]==initial)
        require(pids.insert(parts[1]).inserted)
        let expected = initial=="first" ? [1,1,3,3,6] : initial=="approved" ? [0,0,3,3,6] : [0,0,0,0,0]
        require(parts[3...].compactMap(Int.init)==expected)
    }
    print("PASS four fresh processes, simulated permission and hardware, nine power and fan cycles, one registration, one settings request, no access after revocation")
}
