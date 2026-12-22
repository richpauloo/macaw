import Foundation

/// User settings, read from `~/Library/Application Support/macaw/config.json`.
///
/// The file is data only: numbers, booleans and a few strings, each validated and
/// clamped to a safe range. Nothing in it can make Macaw run other code or relax a
/// security check.
public struct Config: Equatable {
    public struct HUD: Equatable {
        public var width: Int = 720
        public var height: Int = 200
        public var fontSize: Double = 15
        public var opacity: Double = 1.0
        public var screen: String = "main"
        public init() {}
    }

    /// Max seconds between the releases of the two Fn taps.
    public var doubleTapWindow: Double = 0.35
    /// Max seconds a single Fn press may be held and still count as a tap.
    public var maxTapHold: Double = 0.5
    /// The keyboard shortcut that starts and stops a dictation (nil: none, fn only).
    public var shortcut: Shortcut? = .standard
    /// Double-tapping fn also starts and stops a dictation (needs Input Monitoring).
    public var fnDoubleTap: Bool = true
    /// Give up on the final transcription this long after you stop.
    public var transcriptTimeout: Double = 60
    /// Stop and transcribe a recording that runs longer than this (seconds).
    public var maxRecording: Double = 900
    /// Pause after the dictation window hides, before pasting.
    public var pasteSettle: Double = 0.05
    /// Leave the dictation on the clipboard instead of restoring what was there.
    public var keepOnClipboard: Bool = false
    /// Longest wait for the target app to read the pasted text before the clipboard
    /// is restored anyway.
    public var clipboardRestoreTimeout: Double = 1.5
    /// How many recent dictations the menu bar keeps (in memory only; 0 = none).
    public var recentClips: Int = 5
    /// Seconds a recent dictation is kept (0 = until Macaw quits).
    public var recentRetention: Double = 3600
    /// Load the speech model at login so the first dictation is instant.
    public var prestart: Bool = true
    /// Which engine: "auto" (Metal on macOS 26+, else Python), "metal" or "python".
    public var engine: String = "auto"
    /// Which build of Nano the Metal engine runs: "standard" (913 MB) or "compact"
    /// (cohere-metal's 132 MB model, built by scripts/build-compact-model.sh; macOS 26+).
    public var model: String = "standard"
    /// Spoken language: one of `languages`, or "auto" to detect it.
    public var language: String = "en"
    /// "clean" (punctuated, no fillers) or "verbatim" (keeps "uh", repetitions).
    public var mode: String = "clean"
    /// Seconds between live-text updates while you speak (0 = no live text).
    public var previewInterval: Double = 1.0
    public var hud = HUD()

    public init() {}

    public static let engines: Set<String> = ["auto", "metal", "python"]
    public static let models: Set<String> = ["standard", "compact"]
    public static let languages: Set<String> = ["auto", "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko",
                                                "nl", "pl", "pt", "vi", "zh"]
    public static let modes: Set<String> = ["clean", "verbatim"]

    /// Which screen the dictation window appears on: the one you're working on, the one
    /// with the mouse pointer, or the one with the menu bar.
    public static let hudScreens: Set<String> = ["main", "mouse", "macos-menu-bar"]

    /// Parse config JSON. Problems never fail the load: bad values fall back to defaults
    /// and are reported in `warnings`.
    public static func parse(_ data: Data?) -> (config: Config, warnings: [String]) {
        var c = Config()
        var warnings: [String] = []
        guard let data, !data.isEmpty else { return (c, warnings) }
        guard let any = try? JSONSerialization.jsonObject(with: data, options: []),
              let obj = any as? [String: Any] else {
            return (c, ["config.json is not a JSON object; using defaults"])
        }

        func number(_ key: String, _ range: ClosedRange<Double>, into target: inout Double, in dict: [String: Any], prefix: String = "") {
            guard let raw = dict[key] else { return }
            guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
                warnings.append("\(prefix)\(key) must be a number; using \(target)")
                return
            }
            let v = n.doubleValue
            let clamped = min(max(v, range.lowerBound), range.upperBound)
            if clamped != v { warnings.append("\(prefix)\(key)=\(v) is outside \(range.lowerBound)...\(range.upperBound); using \(clamped)") }
            target = clamped
        }
        func bool(_ key: String, into target: inout Bool) {
            guard let raw = obj[key] else { return }
            guard let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                warnings.append("\(key) must be true or false; using \(target)")
                return
            }
            target = n.boolValue
        }
        func choice(_ key: String, _ allowed: Set<String>, into target: inout String) {
            guard let raw = obj[key] else { return }
            guard let v = raw as? String, allowed.contains(v) else {
                warnings.append("\(key) must be one of \(allowed.sorted().joined(separator: ", ")); using \(target)")
                return
            }
            target = v
        }

        let known: Set<String> = [
            "doubleTapWindow", "maxTapHold", "shortcut", "fnDoubleTap", "controlPeriod",
            "transcriptTimeout", "maxRecording",
            "pasteSettle", "keepOnClipboard", "clipboardRestoreTimeout", "recentClips",
            "recentRetention", "prestart", "engine", "model", "language", "mode", "previewInterval", "hud",
        ]
        for key in obj.keys.sorted() where !known.contains(key) {
            warnings.append("unknown setting \(key) ignored")
        }

        number("doubleTapWindow", 0.15...0.8, into: &c.doubleTapWindow, in: obj)
        number("maxTapHold", 0.2...2.0, into: &c.maxTapHold, in: obj)
        number("transcriptTimeout", 5...600, into: &c.transcriptTimeout, in: obj)
        number("maxRecording", 30...3600, into: &c.maxRecording, in: obj)
        number("pasteSettle", 0.0...2.0, into: &c.pasteSettle, in: obj)
        number("clipboardRestoreTimeout", 0.3...10, into: &c.clipboardRestoreTimeout, in: obj)
        number("recentRetention", 0...86_400, into: &c.recentRetention, in: obj)
        number("previewInterval", 0...5, into: &c.previewInterval, in: obj)
        if c.previewInterval > 0 && c.previewInterval < 0.3 {
            warnings.append("previewInterval must be 0 or at least 0.3; using 0.3")
            c.previewInterval = 0.3
        }
        var clips = Double(c.recentClips)
        number("recentClips", 0...20, into: &clips, in: obj)
        c.recentClips = Int(clips.rounded())
        bool("keepOnClipboard", into: &c.keepOnClipboard)
        bool("prestart", into: &c.prestart)
        bool("fnDoubleTap", into: &c.fnDoubleTap)
        if let raw = obj["shortcut"] {
            if let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID(), !n.boolValue {
                c.shortcut = nil
            } else if raw is NSNull {
                c.shortcut = nil
            } else {
                let (s, problem) = Shortcut.parse(raw)
                if let s { c.shortcut = s } else { warnings.append("\(problem ?? "bad shortcut"); using ⌃.") }
            }
        } else {
            // Before 5.0 the only shortcut was Control+period, turned off with
            // "controlPeriod": false.
            var legacy = true
            bool("controlPeriod", into: &legacy)
            if !legacy { c.shortcut = nil }
        }
        if c.shortcut == nil && !c.fnDoubleTap {
            warnings.append("with no shortcut and fnDoubleTap off there's no way to dictate; using ⌃.")
            c.shortcut = .standard
        }
        choice("engine", engines, into: &c.engine)
        choice("model", models, into: &c.model)
        choice("language", languages, into: &c.language)
        choice("mode", modes, into: &c.mode)

        if let raw = obj["hud"] {
            if let h = raw as? [String: Any] {
                var width = Double(c.hud.width), height = Double(c.hud.height)
                number("width", 300...4000, into: &width, in: h, prefix: "hud.")
                number("height", 120...2000, into: &height, in: h, prefix: "hud.")
                number("fontSize", 8...36, into: &c.hud.fontSize, in: h, prefix: "hud.")
                number("opacity", 0.3...1.0, into: &c.hud.opacity, in: h, prefix: "hud.")
                c.hud.width = Int(width.rounded())
                c.hud.height = Int(height.rounded())
                if let s = h["screen"] {
                    if let s = s as? String, hudScreens.contains(s) {
                        c.hud.screen = s
                    } else {
                        warnings.append("hud.screen must be one of \(hudScreens.sorted().joined(separator: ", ")); using \(c.hud.screen)")
                    }
                }
                for key in h.keys.sorted() where !["width", "height", "fontSize", "opacity", "screen"].contains(key) {
                    warnings.append("unknown setting hud.\(key) ignored")
                }
            } else {
                warnings.append("hud must be an object; ignored")
            }
        }
        return (c, warnings)
    }

    /// Load from disk. A missing file is not an error.
    public static func load(path: String) -> (config: Config, warnings: [String]) {
        guard FileManager.default.fileExists(atPath: path) else { return (Config(), []) }
        guard let data = FileManager.default.contents(atPath: path) else {
            return (Config(), ["could not read \(path); using defaults"])
        }
        if data.count > 64 * 1024 { return (Config(), ["config.json is too large; using defaults"]) }
        return parse(data)
    }

    static func isSafeValue(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 2048 && !s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    static func isSafePath(_ s: String) -> Bool {
        isSafeValue(s) && s.hasPrefix("/") && !s.split(separator: "/").contains("..")
    }
}
