import XCTest
@testable import DictateCore

final class ConfigTests: XCTestCase {
    private func parse(_ json: String) -> (Config, [String]) {
        let r = Config.parse(Data(json.utf8))
        return (r.config, r.warnings)
    }

    func testMissingFileGivesDefaults() {
        XCTAssertEqual(Config.parse(nil).config, Config())
        XCTAssertEqual(Config.parse(nil).warnings, [])
    }

    func testGarbageGivesDefaultsWithWarning() {
        let (c, w) = parse("not json")
        XCTAssertEqual(c, Config())
        XCTAssertEqual(w.count, 1)
        XCTAssertEqual(parse("[1,2]").0, Config())
    }

    func testValidValues() {
        let (c, w) = parse("""
        {"engine": "python", "language": "de", "mode": "verbatim", "previewInterval": 0.5,
         "controlPeriod": false, "recentClips": 10, "recentRetention": 0, "keepOnClipboard": true,
         "hud": {"width": 1000, "height": 300, "fontSize": 14, "opacity": 0.9, "screen": "mouse"}}
        """)
        XCTAssertEqual(w, [])
        XCTAssertEqual(c.engine, "python")
        XCTAssertEqual(c.language, "de")
        XCTAssertEqual(c.mode, "verbatim")
        XCTAssertEqual(c.previewInterval, 0.5)
        XCTAssertNil(c.shortcut)
        XCTAssertTrue(c.fnDoubleTap)
        XCTAssertEqual(c.recentClips, 10)
        XCTAssertEqual(c.recentRetention, 0)
        XCTAssertTrue(c.keepOnClipboard)
        XCTAssertEqual(c.hud.width, 1000)
        XCTAssertEqual(c.hud.screen, "mouse")
    }

    func testModel() {
        XCTAssertEqual(Config().model, "standard")
        XCTAssertEqual(parse(#"{"model": "compact"}"#).0.model, "compact")
        let (c, w) = parse(#"{"model": "tiny"}"#)
        XCTAssertEqual(c.model, "standard")
        XCTAssertEqual(w, ["model must be one of compact, standard; using standard"])
        // Settings files from before the 132 MB model keep working, with no warnings.
        XCTAssertEqual(parse(#"{"engine": "metal"}"#).1, [])
    }

    func testBadChoicesFallBack() {
        let (c, w) = parse(#"{"engine": "cloud", "language": "klingon", "mode": 3}"#)
        XCTAssertEqual(c.engine, "auto")
        XCTAssertEqual(c.language, "en")
        XCTAssertEqual(c.mode, "clean")
        XCTAssertEqual(w.count, 3)
    }

    func testOutOfRangeIsClamped() {
        let (c, w) = parse(#"{"doubleTapWindow": 99, "recentClips": 500, "previewInterval": 0.1, "hud": {"opacity": 0}}"#)
        XCTAssertEqual(c.doubleTapWindow, 0.8)
        XCTAssertEqual(c.recentClips, 20)
        XCTAssertEqual(c.previewInterval, 0.3)
        XCTAssertEqual(c.hud.opacity, 0.3)
        XCTAssertEqual(w.count, 4)
    }

    func testPreviewCanBeTurnedOff() {
        XCTAssertEqual(parse(#"{"previewInterval": 0}"#).0.previewInterval, 0)
    }

    func testUnknownAndOldKeysWarn() {
        let (c, w) = parse(#"{"model": "large", "binaryPath": "/x", "env": {}}"#)
        XCTAssertEqual(c, Config())
        XCTAssertEqual(w.count, 3)
    }

    func testShortcut() {
        XCTAssertEqual(Config().shortcut, .standard)
        let (c, w) = parse(#"{"shortcut": {"key": 49, "modifiers": ["option", "control"]}, "fnDoubleTap": false}"#)
        XCTAssertEqual(w, [])
        XCTAssertEqual(c.shortcut, Shortcut(keyCode: 49, modifiers: [.control, .option]))
        XCTAssertEqual(c.shortcut?.display(), "⌃⌥Space")
        XCTAssertFalse(c.fnDoubleTap)
        XCTAssertNil(parse(#"{"shortcut": false}"#).0.shortcut)
        XCTAssertNil(parse(#"{"shortcut": null}"#).0.shortcut)
        // A "shortcut" key wins over the old "controlPeriod".
        XCTAssertEqual(parse(#"{"shortcut": {"key": 122}, "controlPeriod": false}"#).0.shortcut?.display(), "F1")
    }

    func testUnusableShortcutsFallBack() {
        for bad in [#"{"key": 47}"#, #"{"key": 53, "modifiers": ["control"]}"#, #"{"key": 9, "modifiers": ["command"]}"#,
                    #"{"key": 59, "modifiers": ["control"]}"#, #"{"key": 300, "modifiers": ["control"]}"#,
                    #"{"key": 47, "modifiers": ["hyper"]}"#, #"{"key": "a"}"#, #""ctrl+.""#, #"true"#] {
            let (c, w) = parse(#"{"shortcut": \#(bad)}"#)
            XCTAssertEqual(c.shortcut, .standard, bad)
            XCTAssertEqual(w.count, 1, bad)
        }
    }

    func testThereIsAlwaysAWayToDictate() {
        let (c, w) = parse(#"{"shortcut": false, "fnDoubleTap": false}"#)
        XCTAssertEqual(c.shortcut, .standard)
        XCTAssertFalse(c.fnDoubleTap)
        XCTAssertEqual(w.count, 1)
    }

    func testEditKeepsOtherSettings() throws {
        let before = Data(#"{"engine": "python", "hud": {"width": 900}, "controlPeriod": false}"#.utf8)
        let after = try XCTUnwrap(ConfigEdit.apply(set: ["shortcut": Shortcut(keyCode: 2, modifiers: [.control, .shift]).json],
                                                   remove: ["controlPeriod"], to: before))
        let (c, w) = Config.parse(after)
        XCTAssertEqual(w, [])
        XCTAssertEqual(c.engine, "python")
        XCTAssertEqual(c.hud.width, 900)
        XCTAssertEqual(c.shortcut?.display(), "⌃⇧D")
        XCTAssertNil(ConfigEdit.apply(set: ["fnDoubleTap": false], to: Data("{ not json".utf8)))
        XCTAssertNotNil(ConfigEdit.apply(set: ["fnDoubleTap": false], to: nil))
    }

    func testWrongTypes() {
        let (c, w) = parse(#"{"keepOnClipboard": "yes", "doubleTapWindow": true, "hud": []}"#)
        XCTAssertEqual(c, Config())
        XCTAssertEqual(w.count, 3)
    }
}
