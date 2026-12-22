import XCTest
@testable import DictateCore

final class SegmenterTests: XCTestCase {
    private let sr = 16_000
    private func tone(_ seconds: Double, _ amp: Float = 0.3) -> [Float] {
        (0..<Int(seconds * 16_000)).map { amp * sin(Float($0) * 0.05) }
    }
    private func silence(_ seconds: Double) -> [Float] { Array(repeating: 0, count: Int(seconds * 16_000)) }

    func testShortTailIsNotCut() {
        XCTAssertNil(Segmenter().nextCut(tone(10), from: 0))
    }

    func testCutsAtThePause() {
        let audio = tone(20) + silence(0.5) + tone(4)
        let cut = Segmenter().nextCut(audio, from: 0)!
        XCTAssertGreaterThanOrEqual(cut, 20 * sr)
        XCTAssertLessThanOrEqual(cut, Int(20.5 * Double(sr)))
    }

    func testWaitsForAPauseBeforeTheLimit() {
        XCTAssertNil(Segmenter().nextCut(tone(24), from: 0))
    }

    func testCutsByTheLimitWithoutAPause() {
        let cut = Segmenter().nextCut(tone(30), from: 0)!
        XCTAssertLessThanOrEqual(cut, 28 * sr)
        XCTAssertGreaterThanOrEqual(cut, 18 * sr)
    }

    func testRespectsStart() {
        let audio = tone(5) + tone(20) + silence(0.5) + tone(2)
        let cut = Segmenter().nextCut(audio, from: 5 * sr)!
        XCTAssertGreaterThanOrEqual(cut, 25 * sr)
    }

    func testJoiner() {
        XCTAssertEqual(TranscriptJoiner.join([" Hello. ", "", "World "]), "Hello. World")
    }
}

final class RecentClipsTests: XCTestCase {
    func testNewestFirstAndCapacity() {
        var r = RecentClips(capacity: 2, retention: 0)
        let t = Date()
        r.add("a", at: t); r.add("b", at: t); r.add("c", at: t)
        XCTAssertEqual(r.clips.map(\.text), ["c", "b"])
    }

    func testRetention() {
        var r = RecentClips(capacity: 5, retention: 60)
        let t = Date()
        r.add("old", at: t.addingTimeInterval(-120)); r.add("new", at: t)
        r.prune(now: t)
        XCTAssertEqual(r.clips.map(\.text), ["new"])
    }

    func testZeroCapacityKeepsNothing() {
        var r = RecentClips(capacity: 0)
        r.add("x", at: Date())
        XCTAssertTrue(r.clips.isEmpty)
    }

    func testLookupAndClear() {
        var r = RecentClips()
        r.add("x", at: Date())
        let id = r.clips[0].id
        XCTAssertEqual(r.clip(id: id)?.text, "x")
        r.clear()
        XCTAssertNil(r.clip(id: id))
    }

    func testMenuTitle() {
        XCTAssertEqual(RecentClips.menuTitle("one\ntwo"), "one two")
        let long = String(repeating: "a", count: 100)
        XCTAssertEqual(RecentClips.menuTitle(long, maxChars: 10), "aaaaaaaaa…")
    }
}

final class EngineChoiceTests: XCTestCase {
    typealias F = EngineChoice.Facts

    func testAutoPrefersMetalOn26() {
        XCTAssertEqual(EngineChoice.order(setting: "auto", facts: F(macOSMajor: 26, modelExported: true, pythonReady: true)).engines, [.metal, .python])
    }

    func testAutoFallsBackOn15() {
        XCTAssertEqual(EngineChoice.order(setting: "auto", facts: F(macOSMajor: 15, modelExported: true, pythonReady: true)).engines, [.python])
    }

    func testForcedMetalOn15Explains() {
        let r = EngineChoice.order(setting: "metal", facts: F(macOSMajor: 15, modelExported: true, pythonReady: true))
        XCTAssertEqual(r.engines, [])
        XCTAssertTrue(r.problem!.contains("macOS 26"))
    }

    func testNothingInstalled() {
        let r = EngineChoice.order(setting: "auto", facts: F(macOSMajor: 26, modelExported: false, pythonReady: false))
        XCTAssertEqual(r.engines, [])
        XCTAssertTrue(r.problem!.contains("setup-engine"))
    }

    // The 132 MB model (cohere-metal's CompactEngine), opted into with "model": "compact".

    func testCompactFirstOn26WhenBuilt() {
        let f = F(macOSMajor: 26, modelExported: true, pythonReady: true, compactBuilt: true)
        XCTAssertEqual(EngineChoice.order(setting: "auto", model: "compact", facts: f).engines, [.compact, .metal, .python])
        XCTAssertEqual(EngineChoice.order(setting: "metal", model: "compact", facts: f).engines, [.compact, .metal])
        XCTAssertNil(EngineChoice.modelNote(setting: "auto", model: "compact", facts: f))
    }

    func testCompactIsOptIn() {
        let f = F(macOSMajor: 27, modelExported: true, pythonReady: true, compactBuilt: true)
        XCTAssertEqual(EngineChoice.order(setting: "auto", facts: f).engines, [.metal, .python])
        XCTAssertEqual(EngineChoice.order(setting: "auto", model: "standard", facts: f).engines, [.metal, .python])
        XCTAssertNil(EngineChoice.modelNote(setting: "auto", model: "standard", facts: f))
    }

    func testCompactOn15FallsBackToPython() {
        let f = F(macOSMajor: 15, modelExported: true, pythonReady: true, compactBuilt: true)
        let r = EngineChoice.order(setting: "auto", model: "compact", facts: f)
        XCTAssertEqual(r.engines, [.python])
        XCTAssertNil(r.problem)
        XCTAssertTrue(EngineChoice.modelNote(setting: "auto", model: "compact", facts: f)!.contains("macOS 26"))
    }

    func testCompactNotBuiltUsesStandard() {
        let f = F(macOSMajor: 26, modelExported: true, pythonReady: true, compactBuilt: false)
        XCTAssertEqual(EngineChoice.order(setting: "auto", model: "compact", facts: f).engines, [.metal, .python])
        XCTAssertTrue(EngineChoice.modelNote(setting: "auto", model: "compact", facts: f)!.contains("build-compact-model"))
    }

    func testPythonNeverRunsTheCompactModel() {
        let f = F(macOSMajor: 26, modelExported: true, pythonReady: true, compactBuilt: true)
        XCTAssertEqual(EngineChoice.order(setting: "python", model: "compact", facts: f).engines, [.python])
        XCTAssertTrue(EngineChoice.modelNote(setting: "python", model: "compact", facts: f)!.contains("Metal engine"))
    }

    /// The compact model can run with no standard export (it doesn't read it).
    func testCompactAloneIsEnough() {
        let f = F(macOSMajor: 26, modelExported: false, pythonReady: false, compactBuilt: true)
        let r = EngineChoice.order(setting: "auto", model: "compact", facts: f)
        XCTAssertEqual(r.engines, [.compact])
        XCTAssertNil(r.problem)
    }

    func testCompactModelFolder() {
        XCTAssertEqual(Paths(home: "/Users/x").compactModelDir, "/Users/x/.cache/cohere-metal/nano-tiny")
    }
}

/// Regression: the cohere-metal Macaw builds with is the one reviewed and pinned.
final class PinTests: XCTestCase {
    private func read(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }

    func testPackageResolvedMatchesThePin() throws {
        let manifest = try read("Package.swift"), resolved = try read("Package.resolved")
        let pin = manifest.range(of: #"revision: "[0-9a-f]{40}""#, options: .regularExpression).map { String(manifest[$0].dropFirst(11).dropLast()) }
        XCTAssertNotNil(pin, "Package.swift pins cohere-metal to an exact commit")
        XCTAssertTrue(resolved.contains("\"revision\" : \"\(pin ?? "-")\""), "Package.resolved is at the pinned commit")
        XCTAssertFalse(manifest.contains("branch:") || manifest.contains("from:"), "never a moving dependency")
    }
}

final class SidecarWireTests: XCTestCase {
    func testRequestLayout() {
        let d = SidecarWire.request(id: 7, samples: [0.5, -1], language: "en", mode: "clean")
        let hlen = Int(d[0]) | Int(d[1]) << 8 | Int(d[2]) << 16 | Int(d[3]) << 24
        let header = try! JSONSerialization.jsonObject(with: d[4..<(4 + hlen)]) as! [String: Any]
        XCTAssertEqual(header["id"] as? Int, 7)
        XCTAssertEqual(header["samples"] as? Int, 2)
        XCTAssertEqual(d.count, 4 + hlen + 8)
        let floats = d[(4 + hlen)...].withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(floats, [0.5, -1])
    }

    func testParseReplies() {
        XCTAssertEqual(SidecarWire.parse(Data(#"{"ready":true,"device":"mps","model":"m"}"#.utf8)), .ready(device: "mps", model: "m"))
        XCTAssertEqual(SidecarWire.parse(Data(#"{"id":3,"text":"hi"}"#.utf8)), .text(id: 3, text: "hi"))
        XCTAssertEqual(SidecarWire.parse(Data(#"{"id":3,"error":"E"}"#.utf8)), .error(id: 3, message: "E"))
        XCTAssertEqual(SidecarWire.parse(Data("nope".utf8)), .garbage)
    }
}
