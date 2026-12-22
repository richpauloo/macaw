import Foundation

/// The keyboard shortcut that starts and stops a dictation (Control+period unless you
/// choose another). Stored in config.json as `{"key": <macOS key code>, "modifiers": [...]}`.
public struct Shortcut: Equatable, Hashable {
    public struct Modifiers: OptionSet, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)

        /// In the order macOS writes them: ⌃⌥⇧⌘.
        static let ordered: [(Modifiers, name: String, symbol: String, carbon: Int)] = [
            (.control, "control", "⌃", 0x1000), (.option, "option", "⌥", 0x0800),
            (.shift, "shift", "⇧", 0x0200), (.command, "command", "⌘", 0x0100),
        ]
        public var names: [String] { Modifiers.ordered.filter { contains($0.0) }.map(\.name) }
    }

    /// A macOS virtual key code (`kVK_*`), 0...127.
    public var keyCode: UInt16
    public var modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Control+period.
    public static let standard = Shortcut(keyCode: 0x2F, modifiers: [.control])

    /// The modifier mask for Carbon's `RegisterEventHotKey`.
    public var carbonModifiers: Int {
        Modifiers.ordered.filter { modifiers.contains($0.0) }.reduce(0) { $0 | $1.carbon }
    }

    // MARK: Validation

    static let escape: UInt16 = 0x35
    static let functionKeys: Set<UInt16> = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D,
                                            0x67, 0x6F, 0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A]
    /// Command, Shift, Caps Lock, Option, Control (left and right), fn, and the volume keys:
    /// not keys a shortcut can end in.
    static let unusable: Set<UInt16> = [0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x48, 0x49, 0x4A]

    public var isFunctionKey: Bool { Shortcut.functionKeys.contains(keyCode) }

    /// Why this can't be the dictation shortcut, or nil if it can.
    public var problem: String? {
        if keyCode > 0x7F || Shortcut.unusable.contains(keyCode) { return "Choose a key, not just modifiers." }
        if keyCode == Shortcut.escape { return "Escape cancels a dictation, so it can't start one." }
        if isFunctionKey { return nil }
        if modifiers.intersection([.control, .option, .command]).isEmpty {
            return "Hold Control, Option or Command with the key (or use an F-key)."
        }
        // ⌘ on its own with a key belongs to apps: ⌘V, ⌘C, ⌘Q… (Macaw pastes with ⌘V).
        if modifiers == [.command] { return "⌘ with one key belongs to your apps. Add ⌃, ⌥ or ⇧." }
        return nil
    }

    // MARK: Display

    static let specialNames: [UInt16: String] = [
        0x24: "↩", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x75: "⌦", 0x4C: "⌤", 0x47: "⌧",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x73: "↖", 0x77: "↘", 0x74: "⇞", 0x79: "⇟", 0x72: "Help",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8",
        0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12", 0x69: "F13", 0x6B: "F14", 0x71: "F15",
        0x6A: "F16", 0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
        0x41: "Keypad .", 0x43: "Keypad *", 0x45: "Keypad +", 0x4B: "Keypad /", 0x4E: "Keypad -", 0x51: "Keypad =",
        0x52: "Keypad 0", 0x53: "Keypad 1", 0x54: "Keypad 2", 0x55: "Keypad 3", 0x56: "Keypad 4",
        0x57: "Keypad 5", 0x58: "Keypad 6", 0x59: "Keypad 7", 0x5B: "Keypad 8", 0x5C: "Keypad 9",
    ]
    /// What the remaining keys type on a US keyboard (used when the layout can't be read).
    static let usNames: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G", 0x06: "Z", 0x07: "X", 0x08: "C",
        0x09: "V", 0x0A: "§", 0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y", 0x11: "T",
        0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5", 0x18: "=", 0x19: "9", 0x1A: "7",
        0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]", 0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P",
        0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";", 0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N",
        0x2E: "M", 0x2F: ".", 0x32: "`",
    ]

    /// Whether the key's name depends on the keyboard layout (letters, digits, punctuation).
    public var isLayoutKey: Bool { Shortcut.specialNames[keyCode] == nil }

    /// "⌃." or "⌃⌥Space". `typed` is what the key types in the current layout, for
    /// layout keys; nil falls back to a US keyboard.
    public func display(typed: String? = nil) -> String {
        let mods = Modifiers.ordered.filter { modifiers.contains($0.0) }.map(\.symbol).joined()
        return mods + keyName(typed: typed)
    }

    public func keyName(typed: String? = nil) -> String {
        if let special = Shortcut.specialNames[keyCode] { return special }
        if let typed, let clean = Shortcut.printable(typed) { return clean }
        return Shortcut.usNames[keyCode] ?? "key \(keyCode)"
    }

    /// One visible character, upper-cased (a layout can give anything: dead keys, controls).
    static func printable(_ s: String) -> String? {
        guard s.count == 1, let scalar = s.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar),
              !CharacterSet.whitespacesAndNewlines.contains(scalar),
              scalar.properties.generalCategory != .nonspacingMark,
              scalar.properties.generalCategory != .format else { return nil }
        return s.uppercased().count == 1 ? s.uppercased() : s
    }

    // MARK: config.json

    /// `{"key": 47, "modifiers": ["control"]}`
    public var json: [String: Any] { ["key": Int(keyCode), "modifiers": modifiers.names] }

    /// Parse the JSON form. Nil with a reason if it isn't a usable shortcut.
    public static func parse(_ raw: Any) -> (shortcut: Shortcut?, problem: String?) {
        guard let obj = raw as? [String: Any] else {
            return (nil, "shortcut must look like {\"key\": 47, \"modifiers\": [\"control\"]} or be false")
        }
        guard let k = obj["key"] as? NSNumber, CFGetTypeID(k) != CFBooleanGetTypeID(),
              k.doubleValue.isFinite, k.doubleValue == k.doubleValue.rounded(),
              (0...127).contains(k.doubleValue) else {
            return (nil, "shortcut.key must be a macOS key code, 0 to 127")
        }
        var mods: Modifiers = []
        if let names = obj["modifiers"] {
            guard let list = names as? [Any] else { return (nil, "shortcut.modifiers must be a list") }
            for n in list {
                guard let n = n as? String, let m = Modifiers.ordered.first(where: { $0.name == n }) else {
                    return (nil, "shortcut.modifiers can contain control, option, shift and command")
                }
                mods.insert(m.0)
            }
        }
        for key in obj.keys where key != "key" && key != "modifiers" {
            return (nil, "unknown setting shortcut.\(key)")
        }
        let s = Shortcut(keyCode: UInt16(k.intValue), modifiers: mods)
        if let p = s.problem { return (nil, "shortcut \(s.display()) can't be used: \(p)") }
        return (s, nil)
    }
}

/// Changes to config.json made from the menu bar. Every other setting in the file is
/// kept as it is.
public enum ConfigEdit {
    /// The file's new contents with `set` applied and `remove` deleted, or nil if the
    /// current contents aren't a JSON object (then the file is left for you to fix,
    /// never overwritten).
    public static func apply(set: [String: Any], remove: [String] = [], to data: Data?) -> Data? {
        var obj: [String: Any] = [:]
        if let data, !data.isEmpty {
            guard let any = try? JSONSerialization.jsonObject(with: data), let o = any as? [String: Any] else { return nil }
            obj = o
        }
        for k in remove { obj[k] = nil }
        for (k, v) in set { obj[k] = v }
        guard JSONSerialization.isValidJSONObject(obj),
              var out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        out.append(0x0A)
        return out
    }
}
