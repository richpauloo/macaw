import XCTest
@testable import DictateCore

/// Properties: statements that must hold for every input, checked on many random ones
/// (see Property.swift). Example-based tests for the same types live next door.

// MARK: Dictation state machine

final class DictationMachinePropertyTests: XCTestCase {
    /// Random event sequences, checked against a model of the side effects: the
    /// microphone is on exactly while recording, the window shows while recording or
    /// finishing, the right timer runs in each phase, every dictation is abandoned
    /// before the next starts (its audio dropped), and nothing is pasted twice or for a
    /// stale dictation.
    func testSideEffectsAlwaysMatchThePhase() {
        forAll { g in
            var m = DictationMachine(timing: .init(transcriptTimeout: 60, maxRecording: 900))
            var mic = false, hud = false
            var timers = Set<TimerKind>()
            var abandoned = Set<Int>(), delivered = Set<Int>()
            var lastStarted = 0
            for _ in 0..<g.int(1...80) {
                let before = m.phase
                let currentBefore = m.current
                var stale = false
                let commands: [Command]
                switch g.int(0...8) {
                case 0, 1, 2:
                    commands = m.toggle()
                case 3:
                    commands = m.recordingFailed("no mic")
                case 4:
                    let id = g.bool(0.7) ? m.current : g.int(0...6)
                    stale = id != m.current
                    commands = m.finalTranscript(id: id, text: g.bool(0.2) ? " \n " : g.string(maxLength: 8) + " word")
                case 5:
                    let id = g.bool(0.7) ? m.current : g.int(0...6)
                    stale = id != m.current
                    commands = m.finalFailed(id: id, reason: "failed")
                case 6:
                    commands = m.timerFired(g.pick(TimerKind.allCases))
                case 7:
                    commands = m.cancel()
                default:
                    commands = m.delivered()
                }
                if stale { XCTAssertEqual(commands, [], "a stale result changed something") }
                for c in commands {
                    switch c {
                    case .startRecording(let id):
                        XCTAssertEqual(id, lastStarted + 1)
                        if lastStarted > 0 { XCTAssertTrue(abandoned.contains(lastStarted), "dictation \(lastStarted) never abandoned") }
                        XCTAssertFalse(mic)
                        lastStarted = id
                        mic = true
                        hud = true
                    case .stopRecording:
                        XCTAssertTrue(mic, "stopped a microphone that wasn't on")
                        mic = false
                    case .finalize(let id):
                        XCTAssertEqual(id, m.current)
                    case .abandon(let id):
                        abandoned.insert(id)
                    case .hideHUD:
                        hud = false
                    case .deliver(let text):
                        XCTAssertEqual(before, .finishing)
                        XCTAssertFalse(delivered.contains(m.current), "pasted twice")
                        XCTAssertFalse(text.isEmpty)
                        XCTAssertEqual(text, text.trimmingCharacters(in: .whitespacesAndNewlines))
                        delivered.insert(m.current)
                    case .startTimer(let kind, let seconds):
                        XCTAssertGreaterThan(seconds, 0)
                        timers.insert(kind)
                    case .cancelTimer(let kind):
                        timers.remove(kind)
                    case .notify:
                        break
                    }
                }
                XCTAssertEqual(mic, m.phase == .recording)
                XCTAssertEqual(hud, m.phase == .recording || m.phase == .finishing)
                switch m.phase {
                case .recording: XCTAssertEqual(timers, [.maxRecording])
                case .finishing: XCTAssertEqual(timers, [.transcript])
                case .idle, .delivering: XCTAssertEqual(timers, [])
                }
                XCTAssertEqual(m.current, before == .idle && m.phase == .recording ? currentBefore + 1 : currentBefore)
            }
        }
    }

    /// Whatever happened before, cancel never leaves a dictation running, and a toggle
    /// from idle always starts one.
    func testCancelAlwaysStopsAndToggleAlwaysStarts() {
        forAll { g in
            var m = DictationMachine()
            for _ in 0..<g.int(0...20) {
                switch g.int(0...3) {
                case 0: _ = m.toggle()
                case 1: _ = m.timerFired(g.pick(TimerKind.allCases))
                case 2: _ = m.finalTranscript(id: m.current, text: "x")
                default: _ = m.delivered()
                }
            }
            let wasDelivering = m.phase == .delivering
            _ = m.cancel()
            XCTAssertEqual(m.phase, wasDelivering ? .delivering : .idle)
            _ = m.delivered()
            XCTAssertEqual(m.phase, .idle)
            let commands = m.toggle()
            XCTAssertEqual(m.phase, .recording)
            XCTAssertEqual(commands.first, .startRecording(m.current))
        }
    }
}

// MARK: Segmenter

final class SegmenterPropertyTests: XCTestCase {
    /// 1 kHz keeps debug-build tests fast; the segmenter only counts samples.
    private let seg = Segmenter(sampleRate: 1_000, target: 18, limit: 28, window: 0.1)

    private func audio(_ g: inout Gen, seconds: ClosedRange<Double>) -> [Float] {
        var out: [Float] = []
        let total = Int(g.double(seconds) * 1_000)
        while out.count < total {
            let n = min(total - out.count, g.int(50...6_000))
            switch g.int(0...3) {
            case 0: out += Array(repeating: 0, count: n)                                      // silence
            case 1: out += (0..<n).map { _ in Float(g.double(-0.004...0.004)) }               // room noise
            case 2: out += (0..<n).map { _ in Float(g.double(-0.6...0.6)) }                   // speech-like
            default: let a = Float(g.double(0.05...0.9)); out += (0..<n).map { a * sin(Float($0) * 0.3) }
            }
        }
        return out
    }

    func testCutsAreAlwaysInsideTheWindow() {
        forAll(150) { g in
            let a = audio(&g, seconds: 0...45)
            let start = g.int(0...min(a.count, 15_000))
            let tail = a.count - start
            guard let cut = seg.nextCut(a, from: start) else {
                XCTAssertLessThan(tail, 28_000, "a tail past the limit must be cut")
                return
            }
            XCTAssertGreaterThan(tail, 18_000, "cut a tail shorter than the target")
            XCTAssertGreaterThanOrEqual(cut, start + 18_000)
            XCTAssertLessThanOrEqual(cut, min(a.count, start + 28_000))
            // Before the limit, only at a pause.
            if tail < 28_000 {
                let w = 100
                let lo = max(start, cut - w / 2), hi = min(a.count, lo + w)
                let rms = (a[lo..<hi].reduce(0.0) { $0 + Double($1) * Double($1) } / Double(hi - lo)).squareRoot()
                XCTAssertLessThanOrEqual(rms, Segmenter.pauseLevel + 1e-9)
            }
        }
    }

    func testCuttingIsTranslationInvariant() {
        forAll(100) { g in
            let prefix = audio(&g, seconds: 0...5)
            let a = audio(&g, seconds: 15...35)
            XCTAssertEqual(seg.nextCut(prefix + a, from: prefix.count), seg.nextCut(a, from: 0).map { $0 + prefix.count })
        }
    }

    /// Replay the live loop (a tick a second, then the final pass): the pieces cover the
    /// whole recording, none is longer than the limit, and pieces settled while you
    /// speak are at least `target` long.
    func testLiveSegmentationCoversEverythingWithinLimits() {
        forAll(80) { g in
            let a = audio(&g, seconds: 0...120)
            var settled = 0
            var pieces: [(Int, live: Bool)] = []
            var t = 1_000
            while t <= a.count {
                let tail = Array(a[settled..<t])
                if let cut = seg.nextCut(tail, from: 0) { pieces.append((cut, true)); settled += cut }
                t += 1_000
            }
            while a.count - settled > 28_000 {   // LiveTranscriber.continueFinishing
                let tail = Array(a[settled...])
                let cut = seg.nextCut(tail, from: 0) ?? 28_000
                pieces.append((cut, false))
                settled += cut
            }
            pieces.append((a.count - settled, false))
            XCTAssertEqual(pieces.reduce(0) { $0 + $1.0 }, a.count)
            for p in pieces {
                XCTAssertLessThanOrEqual(p.0, 28_000)
                XCTAssertGreaterThanOrEqual(p.0, 0)
                if p.live { XCTAssertGreaterThanOrEqual(p.0, 18_000) }
            }
        }
    }

    func testJoinerKeepsEveryPieceInOrder() {
        forAll { g in
            let pieces = (0..<g.int(0...6)).map { _ in
                g.pick([" ", "", "\n"]) + g.words(0...4).joined(separator: " ") + g.pick([" ", "", "\t"])
            }
            let joined = TranscriptJoiner.join(pieces)
            XCTAssertEqual(joined, joined.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertFalse(joined.contains("  "))
            let expected = pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            XCTAssertEqual(joined, expected.joined(separator: " "))
        }
    }
}

// MARK: Text that gets pasted

final class TextSanitizerPropertyTests: XCTestCase {
    func testOutputIsAlwaysOneCleanLine() {
        forAll(1_000) { g in
            let input = g.string(maxLength: 80)
            guard case .text(let out) = TextSanitizer.sanitize(input) else { return }
            for u in out.unicodeScalars {
                XCTAssertFalse(TextSanitizer.isRemoved(u.value), "kept U+\(String(u.value, radix: 16))")
                XCTAssertFalse(TextSanitizer.isLineBreakOrTab(u.value), "kept a line break or tab")
            }
            XCTAssertFalse(out.contains("  "))
            XCTAssertEqual(out, out.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertLessThanOrEqual(out.unicodeScalars.count, input.unicodeScalars.count)
        }
    }

    func testIdempotent() {
        forAll(1_000) { g in
            let once = TextSanitizer.sanitize(g.string(maxLength: 60))
            if case .text(let t) = once { XCTAssertEqual(TextSanitizer.sanitize(t), once) }
        }
    }

    func testWordsSurviveAnyNoiseBetweenThem() {
        forAll { g in
            let words = g.words(1...10)
            let noise: [String] = [" ", "  ", "\n", "\r\n", "\t", "\u{1B}", "\u{202E}", "\u{FEFF}", "\u{2028}", "\u{E0041}"]
            var s = (0..<g.int(0...2)).map { _ in g.pick(noise) }.joined()
            for (i, w) in words.enumerated() {
                s += w
                if i < words.count - 1 { s += " " + (0..<g.int(0...2)).map { _ in g.pick(noise) }.joined() }
            }
            s += (0..<g.int(0...2)).map { _ in g.pick(noise) }.joined()
            XCTAssertEqual(TextSanitizer.sanitize(s), .text(words.joined(separator: " ")))
        }
    }

    func testTooLongExactlyWhenOverTheLimit() {
        forAll(50) { g in
            let n = TextSanitizer.maxBytes + g.int(-3...3)
            let s = String(repeating: "a", count: n)
            let tooLong = TextSanitizer.sanitize(s) == .tooLong(bytes: n)
            XCTAssertEqual(tooLong, n > TextSanitizer.maxBytes)
        }
    }
}

// MARK: Recent clips

final class RecentClipsPropertyTests: XCTestCase {
    func testNeverMoreThanCapacityNeverStaleNewestFirst() {
        forAll { g in
            var r = RecentClips(capacity: g.int(0...8), retention: g.pick([0, 60, 3600]))
            var now = Date(timeIntervalSince1970: 1_000_000)
            for _ in 0..<g.int(1...60) {
                now += g.double(0...1_500)
                switch g.int(0...9) {
                case 0...5:
                    r.add(g.string(maxLength: 30), at: now)
                    XCTAssertLessThanOrEqual(r.clips.count, max(0, r.capacity))
                case 6:
                    r.prune(now: now)
                    XCTAssertLessThanOrEqual(r.clips.count, max(0, r.capacity))
                    if r.retention > 0 {
                        XCTAssertTrue(r.clips.allSatisfy { now.timeIntervalSince($0.date) <= r.retention })
                    }
                case 7:
                    r.clear()
                    XCTAssertTrue(r.clips.isEmpty)
                case 8:
                    r.capacity = g.int(0...8)
                default:
                    r.retention = g.pick([0, 60, 3600])
                }
                XCTAssertEqual(Set(r.clips.map(\.id)).count, r.clips.count, "ids not unique")
                XCTAssertEqual(r.clips.map(\.date), r.clips.map(\.date).sorted(by: >), "not newest first")
                for c in r.clips { XCTAssertEqual(r.clip(id: c.id), c) }
            }
        }
    }

    func testMenuTitleIsOneShortLine() {
        forAll(1_000) { g in
            let text = g.string(maxLength: 120)
            let max = g.int(2...80)
            let title = RecentClips.menuTitle(text, maxChars: max)
            XCTAssertLessThanOrEqual(title.count, max)
            XCTAssertFalse(title.contains(where: { $0.isNewline || $0 == "\t" }))
        }
    }
}

// MARK: Settings

final class ConfigPropertyTests: XCTestCase {
    private func randomValue(_ g: inout Gen, depth: Int = 0) -> Any {
        switch g.int(0...(depth < 2 ? 7 : 5)) {
        case 0: return g.double(-1e6...1e6)
        case 1: return g.int(-100...100_000)
        case 2: return g.bool()
        case 3: return g.pick(["auto", "metal", "python", "standard", "compact", "en", "fr", "zz", "clean", "verbatim", "main", "mouse", ""])
        case 4: return g.string(maxLength: 10)
        case 5: return NSNull()
        case 6: return (0..<g.int(0...3)).map { _ in randomValue(&g, depth: depth + 1) }
        default:
            var d: [String: Any] = [:]
            for _ in 0..<g.int(0...5) {
                let key = g.pick(["width", "height", "fontSize", "opacity", "screen", "bogus", "key", "modifiers", "key"])
                d[key] = key == "modifiers" && g.bool()
                    ? (0..<g.int(0...4)).map { _ in g.pick(["control", "option", "shift", "command", "fn", ""]) }
                    : randomValue(&g, depth: depth + 1)
            }
            return d
        }
    }

    /// Any JSON at all gives settings inside their documented ranges, never a crash.
    func testEverySettingStaysInRange() {
        let keys = ["doubleTapWindow", "maxTapHold", "controlPeriod", "shortcut", "fnDoubleTap", "shortcut",
                    "transcriptTimeout", "maxRecording",
                    "pasteSettle", "keepOnClipboard", "clipboardRestoreTimeout", "recentClips",
                    "recentRetention", "prestart", "engine", "model", "language", "mode", "previewInterval", "hud", "nonsense"]
        forAll(1_000) { g in
            var obj: [String: Any] = [:]
            for _ in 0..<g.int(0...10) { obj[g.pick(keys)] = randomValue(&g) }
            guard JSONSerialization.isValidJSONObject(obj),
                  let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
            let c = Config.parse(data).config
            XCTAssertTrue((0.15...0.8).contains(c.doubleTapWindow))
            XCTAssertTrue((0.2...2.0).contains(c.maxTapHold))
            XCTAssertTrue((5...600).contains(c.transcriptTimeout))
            XCTAssertTrue((30...3600).contains(c.maxRecording))
            XCTAssertTrue((0...2).contains(c.pasteSettle))
            XCTAssertTrue((0.3...10).contains(c.clipboardRestoreTimeout))
            XCTAssertTrue((0...20).contains(c.recentClips))
            XCTAssertTrue((0...86_400).contains(c.recentRetention))
            XCTAssertTrue(c.previewInterval == 0 || (0.3...5).contains(c.previewInterval))
            XCTAssertTrue(Config.engines.contains(c.engine))
            XCTAssertTrue(Config.models.contains(c.model))
            XCTAssertTrue(Config.languages.contains(c.language))
            XCTAssertTrue(Config.modes.contains(c.mode))
            XCTAssertTrue((300...4000).contains(c.hud.width))
            XCTAssertTrue((120...2000).contains(c.hud.height))
            XCTAssertTrue((8...36).contains(c.hud.fontSize))
            XCTAssertTrue((0.3...1).contains(c.hud.opacity))
            XCTAssertTrue(Config.hudScreens.contains(c.hud.screen))
            // There's always a way to start a dictation, and a shortcut is always usable.
            XCTAssertTrue(c.shortcut != nil || c.fnDoubleTap)
            XCTAssertNil(c.shortcut?.problem)
        }
    }

    /// Changing the shortcut from the menu keeps every other setting exactly as it was.
    func testEditingTheShortcutKeepsEverythingElse() {
        let keys = ["doubleTapWindow", "maxTapHold", "transcriptTimeout", "engine", "model", "language", "mode",
                    "previewInterval", "hud", "recentClips", "keepOnClipboard", "nonsense"]
        forAll(500) { g in
            var obj: [String: Any] = [:]
            for _ in 0..<g.int(0...8) { obj[g.pick(keys)] = randomValue(&g) }
            guard JSONSerialization.isValidJSONObject(obj),
                  let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
            let shortcut = Shortcut(keyCode: UInt16(g.int(0...127)), modifiers: .init(rawValue: g.int(0...15)))
            guard shortcut.problem == nil else { return }
            let fn = g.bool()
            guard let edited = ConfigEdit.apply(set: ["shortcut": shortcut.json, "fnDoubleTap": fn],
                                                remove: ["controlPeriod"], to: data) else { return XCTFail("refused") }
            var before = Config.parse(data).config
            let after = Config.parse(edited).config
            before.shortcut = shortcut
            before.fnDoubleTap = fn
            XCTAssertEqual(after, before)
        }
    }
}

// MARK: Shortcut

final class ShortcutPropertyTests: XCTestCase {
    /// Every key and modifier combination either is refused with a reason, or survives
    /// a trip through config.json unchanged.
    func testUsableShortcutsRoundTrip() {
        forAll(2_000) { g in
            let s = Shortcut(keyCode: UInt16(g.int(0...140)), modifiers: .init(rawValue: g.int(0...15)))
            let (back, problem) = Shortcut.parse(s.json)
            if s.problem == nil {
                XCTAssertEqual(back, s)
                XCTAssertNil(problem)
            } else {
                XCTAssertNil(back)
                XCTAssertNotNil(problem)
            }
        }
    }

    /// The rules: never Escape or a bare modifier, never a plain key, never ⌘ with one key
    /// (Macaw pastes with ⌘V); F-keys may stand alone.
    func testRefusedShortcuts() {
        forAll(2_000) { g in
            let s = Shortcut(keyCode: UInt16(g.int(0...127)), modifiers: .init(rawValue: g.int(0...15)))
            guard s.problem == nil else { return }
            XCTAssertNotEqual(s.keyCode, 0x35)
            XCTAssertFalse(Shortcut.unusable.contains(s.keyCode))
            XCTAssertTrue(s.isFunctionKey || !s.modifiers.intersection([.control, .option, .command]).isEmpty)
            XCTAssertTrue(s.isFunctionKey || s.modifiers != [.command])
        }
        XCTAssertNotNil(Shortcut(keyCode: 0x09, modifiers: [.command]).problem)   // ⌘V
        XCTAssertNil(Shortcut(keyCode: 0x7A, modifiers: []).problem)              // F1
    }

    /// The menu shows modifiers in macOS order and a readable key, whatever the layout gives.
    func testDisplay() {
        forAll(1_000) { g in
            let s = Shortcut(keyCode: UInt16(g.int(0...127)), modifiers: .init(rawValue: g.int(0...15)))
            let typed: String? = g.bool() ? g.string(maxLength: 3) : nil
            let text = s.display(typed: typed)
            let symbols = text.prefix(while: { "⌃⌥⇧⌘".contains($0) })
            XCTAssertEqual(String(symbols), s.modifiers.names.map { ["control": "⌃", "option": "⌥", "shift": "⇧", "command": "⌘"][$0]! }.joined())
            let key = text.dropFirst(symbols.count)
            XCTAssertFalse(key.isEmpty)
            XCTAssertFalse(key.contains(where: { $0.isNewline }))
        }
        XCTAssertEqual(Shortcut.standard.display(), "⌃.")
        XCTAssertEqual(Shortcut(keyCode: 0x00, modifiers: [.command, .shift, .option, .control]).display(), "⌃⌥⇧⌘A")
        XCTAssertEqual(Shortcut(keyCode: 0x0C, modifiers: [.control]).display(typed: "a"), "⌃A")   // AZERTY
    }

    func testCarbonModifiers() {
        XCTAssertEqual(Shortcut.standard.carbonModifiers, 0x1000)
        XCTAssertEqual(Shortcut(keyCode: 1, modifiers: [.command, .shift, .option, .control]).carbonModifiers, 0x1B00)
    }

    func testRandomBytesNeverCrash() {
        forAll(1_000) { g in
            let bytes = (0..<g.int(0...200)).map { _ in UInt8(g.int(0...255)) }
            _ = Config.parse(Data(bytes))
        }
    }
}

// MARK: Helper protocol

final class SidecarWirePropertyTests: XCTestCase {
    /// Decode a request the way Resources/macaw-engine.py does.
    private func decode(_ d: Data) -> (header: [String: Any], samples: [Float])? {
        guard d.count >= 4 else { return nil }
        let hlen = Int(d[0]) | Int(d[1]) << 8 | Int(d[2]) << 16 | Int(d[3]) << 24
        guard d.count >= 4 + hlen,
              let h = (try? JSONSerialization.jsonObject(with: d.subdata(in: 4..<(4 + hlen)))) as? [String: Any] else { return nil }
        let body = d.subdata(in: (4 + hlen)..<d.count)
        let samples = body.withUnsafeBytes { raw in
            (0..<(body.count / 4)).map { Float(bitPattern: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self).littleEndian) }
        }
        return (h, samples)
    }

    func testRequestsRoundTrip() {
        forAll { g in
            let id = g.int(0...Int(Int32.max))
            let samples = (0..<g.int(0...5_000)).map { _ in Float(g.double(-1...1)) }
            let lang = g.pick(Array(Config.languages)), mode = g.pick(Array(Config.modes))
            let data = SidecarWire.request(id: id, samples: samples, language: lang, mode: mode)
            guard let (h, back) = decode(data) else { return XCTFail("undecodable") }
            XCTAssertEqual(h["id"] as? Int, id)
            XCTAssertEqual(h["samples"] as? Int, samples.count)
            XCTAssertEqual(h["language"] as? String, lang)
            XCTAssertEqual(h["mode"] as? String, mode)
            XCTAssertEqual(back, samples)
            XCTAssertLessThanOrEqual(data.count - 4 - samples.count * 4, 4096, "header over the helper's limit")
        }
    }

    func testRepliesClassifyCorrectly() throws {
        try forAll { g in
            let id = g.int(0...1_000_000)
            // Foundation drops a byte-order mark at the start of a JSON string value. Harmless
            // (the sanitizer removes BOMs from transcripts anyway), so not part of the property.
            var text = g.string(maxLength: 50)
            while text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
            switch g.int(0...2) {
            case 0:
                let line = try JSONSerialization.data(withJSONObject: ["id": id, "text": text])
                XCTAssertEqual(SidecarWire.parse(line), .text(id: id, text: text))
            case 1:
                let line = try JSONSerialization.data(withJSONObject: ["id": id, "error": text])
                XCTAssertEqual(SidecarWire.parse(line), .error(id: id, message: text))
            default:
                let line = try JSONSerialization.data(withJSONObject: ["ready": true, "device": text, "model": "m"])
                XCTAssertEqual(SidecarWire.parse(line), .ready(device: text, model: "m"))
            }
        }
    }

    func testGarbageNeverCrashes() {
        forAll(2_000) { g in
            let bytes = (0..<g.int(0...300)).map { _ in UInt8(g.int(0...255)) }
            _ = SidecarWire.parse(Data(bytes))
            let s = g.string(maxLength: 60)
            _ = SidecarWire.parse(Data(("{\"id\":\(g.int(-5...5)),\"text\":" + s + "}").utf8))
        }
        XCTAssertEqual(SidecarWire.parse(Data(count: SidecarWire.maxLine + 1)), .garbage)
    }
}

// MARK: Fn double tap

final class FnTapDetectorPropertyTests: XCTestCase {
    /// Two clean taps whose releases are within the window are a double tap.
    func testCleanDoubleTapsAreRecognised() {
        forAll { g in
            var d = FnTapDetector(doubleTapWindow: 0.35, maxHold: 0.5)
            var t = g.double(0...100)
            let hold1 = g.double(0.01...0.45), hold2 = g.double(0.01...0.2)
            let gap = g.double(0.01...(0.34 - hold2))
            XCTAssertEqual(d.feed(KeySample(kind: .flagsChanged, fn: true, time: t)), .none)
            t += hold1
            guard case .tap = d.feed(KeySample(kind: .flagsChanged, fn: false, time: t)) else { return XCTFail("no tap") }
            t += gap
            XCTAssertEqual(d.feed(KeySample(kind: .flagsChanged, fn: true, time: t)), .none)
            t += hold2
            XCTAssertEqual(d.feed(KeySample(kind: .flagsChanged, fn: false, time: t)), .doubleTap)
        }
    }

    /// Random keyboard traffic: a double tap only ever comes from a clean Fn release,
    /// never twice in a row, and never if another key was pressed since the last Fn tap.
    func testRandomTrafficNeverFakesADoubleTap() {
        forAll { g in
            var d = FnTapDetector(doubleTapWindow: g.double(0.15...0.8), maxHold: g.double(0.2...2))
            var t = 0.0
            var cleanTapsSinceInterruption = 0
            var lastWasDouble = false
            for _ in 0..<g.int(1...60) {
                t += g.double(0...0.6)
                let sample: KeySample
                switch g.int(0...5) {
                case 0, 1: sample = KeySample(kind: .flagsChanged, fn: true, otherModifiers: g.bool(0.15), time: t)
                case 2, 3: sample = KeySample(kind: .flagsChanged, fn: false, otherModifiers: g.bool(0.15), time: t)
                case 4: sample = KeySample(kind: .keyDown, keyCode: UInt16(g.int(0...127)), fn: g.bool(), time: t)
                default: sample = KeySample(kind: .keyDown, keyCode: g.pick([63, 179]), fn: true, time: t)
                }
                let event = d.feed(sample)
                if sample.kind == .keyDown && !FnTapDetector.fnKeyCodes.contains(sample.keyCode) {
                    cleanTapsSinceInterruption = 0
                }
                switch event {
                case .doubleTap:
                    XCTAssertEqual(sample.kind, .flagsChanged)
                    XCTAssertFalse(sample.fn)
                    XCTAssertFalse(lastWasDouble, "two double taps in a row")
                    XCTAssertGreaterThanOrEqual(cleanTapsSinceInterruption, 1, "a double tap across another key")
                    cleanTapsSinceInterruption = 0
                    lastWasDouble = true
                case .tap:
                    XCTAssertEqual(sample.kind, .flagsChanged)
                    cleanTapsSinceInterruption += 1
                    lastWasDouble = false
                case .none:
                    if sample.kind == .flagsChanged && !sample.fn { lastWasDouble = false }
                }
            }
        }
    }
}

// MARK: Engine choice and self-test

final class EngineChoicePropertyTests: XCTestCase {
    func testOnlyViableEnginesAreChosen() {
        forAll { g in
            let facts = EngineChoice.Facts(macOSMajor: g.int(13...30), modelExported: g.bool(), pythonReady: g.bool())
            let setting = g.pick(["auto", "metal", "python", "bogus"])
            let (engines, problem) = EngineChoice.order(setting: setting, facts: facts)
            XCTAssertEqual(problem == nil, !engines.isEmpty)
            XCTAssertEqual(Set(engines).count, engines.count)
            if engines.contains(.metal) { XCTAssertTrue(facts.macOSMajor >= 26 && facts.modelExported) }
            if engines.contains(.python) { XCTAssertTrue(facts.pythonReady) }
            if setting == "metal" { XCTAssertFalse(engines.contains(.python)) }
            if setting == "python" { XCTAssertFalse(engines.contains(.metal)) }
            if setting != "python", engines.count == 2 { XCTAssertEqual(engines, [.metal, .python]) }
        }
    }

    private func randomChoice(_ g: inout Gen) -> (setting: String, model: String, facts: EngineChoice.Facts) {
        (g.pick(["auto", "metal", "python", "bogus"]), g.pick(["standard", "compact", "bogus"]),
         EngineChoice.Facts(macOSMajor: g.int(13...30), modelExported: g.bool(), pythonReady: g.bool(), compactBuilt: g.bool()))
    }

    /// The 132 MB model is tried only when you asked for it and it can run, and then first.
    func testCompactOnlyWhenAskedForAndUsable() {
        forAll(2_000) { g in
            let (setting, model, facts) = randomChoice(&g)
            let (engines, problem) = EngineChoice.order(setting: setting, model: model, facts: facts)
            XCTAssertEqual(problem == nil, !engines.isEmpty)
            XCTAssertEqual(Set(engines).count, engines.count)
            let usable = model == "compact" && setting != "python" && facts.macOSMajor >= 26 && facts.compactBuilt
            XCTAssertEqual(engines.contains(.compact), usable)
            if usable { XCTAssertEqual(engines.first, .compact) }
            // A note exactly when you asked for it and it won't be used.
            XCTAssertEqual(EngineChoice.modelNote(setting: setting, model: model, facts: facts) != nil,
                           model == "compact" && !usable)
        }
    }

    /// Regression: asking for the 132 MB model never changes what happens without it.
    /// Take it out of the list (it failed to load, or its self-test) and what's left is
    /// exactly the standard model's list, so the fallback is the engine you had before.
    func testCompactNeverChangesTheFallback() {
        forAll(2_000) { g in
            let (setting, model, facts) = randomChoice(&g)
            let standard = EngineChoice.order(setting: setting, facts: facts)
            XCTAssertEqual(EngineChoice.order(setting: setting, model: "standard", facts: facts).engines, standard.engines)
            let asked = EngineChoice.order(setting: setting, model: model, facts: facts)
            XCTAssertEqual(asked.engines.filter { $0 != .compact }, standard.engines)
            if !asked.engines.contains(.compact) { XCTAssertEqual(asked.problem, standard.problem) }
            // Whether the compact model is built matters only to the compact model.
            var unbuilt = facts
            unbuilt.compactBuilt = false
            XCTAssertEqual(EngineChoice.order(setting: setting, model: model, facts: unbuilt).engines, standard.engines)
        }
    }

    func testSelfTestScore() {
        forAll { g in
            let expected = g.words(1...12).joined(separator: " ")
            let heard = g.words(0...12).joined(separator: g.pick([" ", ", ", ". "]))
            let s = SelfTest.score(expected: expected, heard: heard)
            XCTAssertTrue((0...1).contains(s))
            XCTAssertEqual(SelfTest.score(expected: expected, heard: expected.uppercased() + "!"), 1)
            XCTAssertEqual(SelfTest.score(expected: expected, heard: ""), 0)
            XCTAssertEqual(SelfTest.score(expected: expected, heard: heard.split(separator: " ").reversed().joined(separator: " ")),
                           s, accuracy: 1e-12, "order shouldn't matter")
            XCTAssertGreaterThanOrEqual(SelfTest.score(expected: expected, heard: heard + " " + g.words(1...3).joined(separator: " ")), s)
        }
        XCTAssertTrue(SelfTest.passes(expected: SelfTest.sentence, heard: "The quick brown fox jumped over the lazy dog"))
        XCTAssertFalse(SelfTest.passes(expected: SelfTest.sentence, heard: "Thank you."))
    }
}

// MARK: Helper sandbox profile

final class HelperSandboxPropertyTests: XCTestCase {
    /// Undo `HelperSandbox.quote`, scalar by scalar like the sandbox's own parser (Swift
    /// characters would merge e.g. U+0603, a "prepend" mark, with the closing quote).
    private func unquote(_ s: String.UnicodeScalarView.SubSequence) -> String? {
        guard s.first == "\"", s.last == "\"", s.count >= 2 else { return nil }
        var out = String.UnicodeScalarView(), escaped = false
        for u in s.dropFirst().dropLast() {
            if escaped { out.append(u); escaped = false } else if u == "\\" { escaped = true } else if u == "\"" { return nil } else { out.append(u) }
        }
        return escaped ? nil : String(out)
    }

    func testAnyPathIsQuotedSafely() {
        forAll(1_000) { g in
            let paths = (0..<g.int(0...3)).map { _ in "/" + g.string(maxLength: 30) }
            let profile = HelperSandbox.profile(writable: paths)
            XCTAssertTrue(profile.contains("(deny network*)\n"))
            XCTAssertTrue(profile.contains("(deny file-write*)\n"))
            let lines = profile.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
            XCTAssertEqual(lines.count, 5 + paths.count, "a path broke out of its line")
            let prefix = Array("(allow file-write* (subpath ".unicodeScalars), suffix = Array("))".unicodeScalars)
            for (line, path) in zip(lines.suffix(paths.count), paths) {
                XCTAssertTrue(line.starts(with: prefix) && Array(line.suffix(2)) == suffix)
                let literal = line.dropFirst(prefix.count).dropLast(suffix.count)
                var expected = String.UnicodeScalarView()
                for u in path.unicodeScalars { expected.append(["\n", "\r", "\0"].contains(u) ? "?" : u) }
                XCTAssertEqual(unquote(literal), String(expected))
            }
        }
    }

    func testRelativePathsAreIgnored() {
        XCTAssertFalse(HelperSandbox.profile(writable: ["relative", ""]).contains("subpath"))
    }
}
