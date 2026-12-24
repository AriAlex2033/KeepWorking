import Carbon
import AppKit

final class GlobalKeys {
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    var invoke: (Int)->Void = { _ in }
    private let codes: [String:Int] = [
        "A":0,"S":1,"D":2,"F":3,"H":4,"G":5,"Z":6,"X":7,"C":8,"V":9,"B":11,"Q":12,"W":13,
        "E":14,"R":15,"Y":16,"T":17,"O":31,"U":32,"I":34,"P":35,"L":37,"J":38,"K":40,
        "N":45,"M":46
    ]
    func clear() {
        refs.forEach { _ = UnregisterEventHotKey($0) }
        refs.removeAll()
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
    func apply(_ options: Options) -> Set<Int> {
        clear()
        guard options.shortcuts && options.valid else { return [] }
        var conflicts = Set<Int>()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(),{ _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event,EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == 0x4b573230 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<GlobalKeys>.fromOpaque(context).takeUnretainedValue()
            owner.invoke(Int(key.id))
            return noErr
        },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&handler)
        let masks: [Int] = [controlKey|optionKey,controlKey|shiftKey,cmdKey|optionKey,controlKey|optionKey|shiftKey,cmdKey|optionKey|shiftKey]
        for (i, key) in options.keys.enumerated() where key.enabled {
            guard status == noErr, let code = codes[key.key] else { conflicts.insert(i); continue }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature:0x4b573230,id:UInt32(i))
            let result = RegisterEventHotKey(UInt32(code),UInt32(masks[key.modifiers]),id,GetApplicationEventTarget(),0,&ref)
            if result == noErr, let ref { refs.append(ref) } else { conflicts.insert(i) }
        }
        return conflicts
    }
    deinit { clear() }
}
