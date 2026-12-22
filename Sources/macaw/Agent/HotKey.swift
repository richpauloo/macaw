import Carbon.HIToolbox
import DictateCore

/// The global dictation shortcut (Control+period unless you pick another), through Carbon's hot key API: the
/// keystroke is taken by Macaw and doesn't reach your app, and no permission is needed.
final class HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var handlerInstalled = false
    private static let signature: OSType = 0x4D43_4157   // "MCAW"

    private var ref: EventHotKeyRef?
    private let id: UInt32

    init?(keyCode: Int, modifiers: Int, id: UInt32, action: @escaping () -> Void) {
        self.id = id
        HotKey.installHandler()
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers),
                                         EventHotKeyID(signature: HotKey.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, ref != nil else { return nil }
        HotKey.actions[id] = action
    }

    convenience init?(_ shortcut: Shortcut, id: UInt32 = 1, action: @escaping () -> Void) {
        self.init(keyCode: Int(shortcut.keyCode), modifiers: shortcut.carbonModifiers, id: id, action: action)
    }

    /// Whether macOS lets Macaw take `shortcut` (another app may already have it).
    static func isAvailable(_ shortcut: Shortcut) -> Bool {
        guard let probe = HotKey(shortcut, id: 99, action: {}) else { return false }
        probe.unregister()
        return true
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        HotKey.actions[id] = nil
    }

    deinit { unregister() }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if status == noErr, hk.signature == HotKey.signature, let action = HotKey.actions[hk.id] {
                DispatchQueue.main.async(execute: action)
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
