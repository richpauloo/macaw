import XCTest
@testable import DictateCore

final class TextSanitizerTests: XCTestCase {
    private func clean(_ s: String) -> String? {
        if case .text(let t) = TextSanitizer.sanitize(s) { return t }
        return nil
    }

    func testPlainTextUnchanged() {
        XCTAssertEqual(clean("Hello, world. Let's meet at 3pm?"), "Hello, world. Let's meet at 3pm?")
    }

    func testTrimsWhitespace() {
        XCTAssertEqual(clean("  hi there \n\n"), "hi there")
    }

    func testLineBreaksAndTabsBecomeOneSpace() {
        // A newline pasted into a terminal would press Return.
        XCTAssertEqual(clean("a\tb\nc"), "a b c")
        XCTAssertEqual(clean("a\r\nb\rc\u{2028}d\u{2029}e\u{85}f\u{0B}g\u{0C}h"), "a b c d e f g h")
        XCTAssertEqual(clean("rm -rf build\n"), "rm -rf build")
        XCTAssertEqual(clean("one  \n\n  two"), "one two")
    }

    func testStripsTerminalEscapes() {
        // ESC [201~ would end a bracketed paste in a terminal; ESC ] 52 writes the clipboard.
        XCTAssertEqual(clean("ls\u{1B}[201~; rm -rf ~\u{1B}[200~"), "ls[201~; rm -rf ~[200~")
        XCTAssertEqual(clean("x\u{1B}]52;c;ZXZpbA==\u{07}y"), "x]52;c;ZXZpbA==y")
    }

    func testStripsC0AndC1Controls() {
        XCTAssertEqual(clean("a\u{00}b\u{08}c\u{7F}d\u{9B}e"), "abcde")
    }

    func testStripsBidiOverrides() {
        XCTAssertEqual(clean("abc\u{202E}def\u{2066}ghi\u{2069}"), "abcdefghi")
    }

    func testStripsTagCharactersAndBOM() {
        let hidden = String(String.UnicodeScalarView([0xE0041, 0xE0042].compactMap(Unicode.Scalar.init)))
        XCTAssertEqual(clean("\u{FEFF}visible\(hidden)"), "visible")
    }

    func testKeepsEmojiAndNonLatin() {
        XCTAssertEqual(clean("👩‍💻 مرحبا 日本語 ñ"), "👩‍💻 مرحبا 日本語 ñ")
    }

    func testEmpty() {
        XCTAssertEqual(TextSanitizer.sanitize("   \u{1B}\n "), .empty)
        XCTAssertEqual(TextSanitizer.sanitize(""), .empty)
    }

    func testTooLong() {
        let s = String(repeating: "a", count: TextSanitizer.maxBytes + 1)
        XCTAssertEqual(TextSanitizer.sanitize(s), .tooLong(bytes: TextSanitizer.maxBytes + 1))
    }
}
