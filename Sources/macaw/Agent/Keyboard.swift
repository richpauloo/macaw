import AppKit
import DictateCore
import Carbon.HIToolbox

/// Synthetic keystrokes (only Cmd+V, to paste). Every event we post carries `marker`,
/// so our own event tap can tell them apart from real typing. Keys for the dictation
/// session never go through here: they are written straight into its terminal.
enum Keyboard {
    static let marker: Int64 = 0x4344_4943   // "CDIC"

    static let escape = CGKeyCode(kVK_Escape)

    /// Press and release a key, either into one process or (pid nil) into the system
    /// event stream, which delivers it to the frontmost app.
    static func press(_ key: CGKeyCode, flags: CGEventFlags = [], to pid: pid_t?) {
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return }
        for e in [down, up] {
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: marker)
        }
        if let pid {
            down.postToPid(pid)
            up.postToPid(pid)
        } else {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    /// What `keyCode` types on its own in the current keyboard layout ("." for the
    /// period key on a US keyboard, "A" for the Q position on AZERTY), for showing a
    /// shortcut. Nil if the layout can't be read.
    static func typedCharacter(keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes -> String? in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var dead: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }

    /// "⌃." for a shortcut, with the key as your keyboard layout labels it.
    static func display(_ shortcut: Shortcut) -> String {
        shortcut.display(typed: shortcut.isLayoutKey ? typedCharacter(keyCode: shortcut.keyCode) : nil)
    }

    /// The key that types `character` in the current keyboard layout (so Cmd+V works on
    /// Dvorak, AZERTY, ...). Falls back to the ANSI position.
    static func keyCode(for character: Character, withCommand: Bool = false) -> CGKeyCode {
        let fallback: [Character: Int] = ["e": kVK_ANSI_E, "u": kVK_ANSI_U, "v": kVK_ANSI_V]
        let ansi = CGKeyCode(fallback[character] ?? kVK_ANSI_V)
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return ansi }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let modifiers: UInt32 = withCommand ? UInt32((cmdKey >> 8) & 0xFF) : 0
        let target = String(character).lowercased()
        return data.withUnsafeBytes { bytes -> CGKeyCode in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return ansi }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), modifiers,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                            &dead, chars.count, &length, &chars)
                if status == noErr, length == 1,
                   String(utf16CodeUnits: chars, count: 1).lowercased() == target {
                    return CGKeyCode(code)
                }
            }
            return ansi
        }
    }
}
