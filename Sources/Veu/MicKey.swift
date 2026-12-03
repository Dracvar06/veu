import AppKit
import Carbon
import IOKit.hidsystem

/// The key with a microphone on it (F5 on MacBooks), which macOS uses for Siri or its own dictation.
/// While this is on, the keyboard sends F20 instead, a key nothing uses, and Veu takes F20. It's the same thing
/// `hidutil` does: it needs no driver, it ends with a restart, and Veu undoes it when it quits. Fn + F5 stays F5.
final class MicKey {
    static let keyCode: Int64 = 90  // F20
    private static let from = 0xC_0000_00CF, to = 0x7_0000_006F
    private static let property = "UserKeyMapping"
    private static let source = "HIDKeyboardModifierMappingSrc", destination = "HIDKeyboardModifierMappingDst"

    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Other remappings you may have stay as they are. False if macOS refused.
    @discardableResult
    static func remap(_ on: Bool) -> Bool {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let now = IOHIDEventSystemClientCopyProperty(client, property as CFString) as? [[String: Any]] ?? []
        let ours = { (m: [String: Any]) in (m[source] as? Int) == from && (m[destination] as? Int) == to }
        if now.contains(where: ours) == on { return true }
        var new = now.filter { !ours($0) }
        if on {
            guard !new.contains(where: { ($0[source] as? Int) == from }) else { return false }  // you already use it for something
            new.append([source: from, destination: to])
        }
        return IOHIDEventSystemClientSetProperty(client, property as CFString, new as CFArray)
    }

    func set(_ on: Bool) {
        guard on else {
            Self.remap(false)
            if let hotKey { UnregisterEventHotKey(hotKey) }
            hotKey = nil
            return
        }
        if handler == nil {
            var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                          EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, me in
                guard let event, let me else { return OSStatus(eventNotHandledErr) }
                let key = Unmanaged<MicKey>.fromOpaque(me).takeUnretainedValue()
                GetEventKind(event) == UInt32(kEventHotKeyPressed) ? key.onPress() : key.onRelease()
                return noErr
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        if hotKey == nil {
            RegisterEventHotKey(UInt32(Self.keyCode), 0, EventHotKeyID(signature: 0x5665_754D, id: 1),
                                GetApplicationEventTarget(), 0, &hotKey)
        }
        let ok = hotKey != nil && Self.remap(true)
        Log.write("microphone key: \(ok ? "on" : "couldn't take it")")
    }
}
