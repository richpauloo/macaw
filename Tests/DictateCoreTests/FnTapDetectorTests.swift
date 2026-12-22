import XCTest
@testable import DictateCore

final class FnTapDetectorTests: XCTestCase {
    private func down(_ t: Double, others: Bool = false) -> KeySample {
        KeySample(kind: .flagsChanged, fn: true, otherModifiers: others, time: t)
    }
    private func up(_ t: Double, others: Bool = false) -> KeySample {
        KeySample(kind: .flagsChanged, fn: false, otherModifiers: others, time: t)
    }
    private func key(_ t: Double, code: UInt16 = 0, fn: Bool = false) -> KeySample {
        KeySample(kind: .keyDown, keyCode: code, fn: fn, time: t)
    }

    /// Feeds events and returns the indices at which a double tap fired.
    private func run(_ events: [KeySample], window: Double = 0.35, hold: Double = 0.5) -> [Int] {
        var d = FnTapDetector(doubleTapWindow: window, maxHold: hold)
        return events.enumerated().compactMap { d.feed($0.element) == .doubleTap ? $0.offset : nil }
    }

    func testDoubleTapFires() {
        XCTAssertEqual(run([down(0), up(0.08), down(0.2), up(0.28)]), [3])
    }

    func testSingleTapDoesNot() {
        XCTAssertEqual(run([down(0), up(0.08)]), [])
    }

    func testTapsTooFarApartDoNot() {
        XCTAssertEqual(run([down(0), up(0.08), down(0.5), up(0.58)]), [])
    }

    func testThirdTapStartsANewSequence() {
        // tap, tap (fires), tap -> only one double tap; a fourth tap makes another.
        let events = [down(0), up(0.05), down(0.15), up(0.2), down(0.3), up(0.35), down(0.45), up(0.5)]
        XCTAssertEqual(run(events), [3, 7])
    }

    func testFnWithOtherKeyIsNotATap() {
        // Fn+Left (Home) twice must not dictate.
        let events = [down(0), key(0.02, code: 123, fn: true), up(0.08),
                      down(0.15), key(0.17, code: 123, fn: true), up(0.22)]
        XCTAssertEqual(run(events), [])
    }

    func testFnKeyItselfReportsKeyDownAndStillCounts() {
        // Some keyboards report the Globe key as keyDown 63 or 179.
        let events = [down(0), key(0.01, code: 63, fn: true), up(0.08),
                      down(0.2), key(0.21, code: 179, fn: true), up(0.28)]
        XCTAssertEqual(run(events), [5])
    }

    func testOtherKeyBetweenTapsResets() {
        XCTAssertEqual(run([down(0), up(0.05), key(0.1, code: 0), down(0.15), up(0.2)]), [])
    }

    func testFnWithModifierIsNotATap() {
        XCTAssertEqual(run([down(0), down(0.02, others: true), up(0.05),
                            down(0.15), up(0.2)]), [])
    }

    func testModifierChangeBetweenTapsResets() {
        // Shift pressed and released between the taps.
        XCTAssertEqual(run([down(0), up(0.05), up(0.08, others: true), up(0.1), down(0.15), up(0.2)]), [])
    }

    func testLongHoldIsNotATap() {
        XCTAssertEqual(run([down(0), up(0.9), down(1.0), up(1.05)]), [])
        XCTAssertEqual(run([down(0), up(0.05), down(0.1), up(0.8)]), [])
    }

    func testRepeatedFnFlagsWhileHeldAreIgnored() {
        XCTAssertEqual(run([down(0), down(0.02), up(0.05), down(0.15), down(0.16), up(0.2)]), [3 + 2])
    }

    func testClockGoingBackwardsDoesNotFire() {
        XCTAssertEqual(run([down(1.0), up(1.05), down(0.1), up(0.15)]), [])
    }

    func testResetClearsPendingTap() {
        var d = FnTapDetector()
        _ = d.feed(down(0)); _ = d.feed(up(0.05))
        d.reset()
        _ = d.feed(down(0.1))
        XCTAssertEqual(d.feed(up(0.15)), .tap(sincePrevious: nil))
    }

    func testSingleTapsAreReportedForDiagnostics() {
        var d = FnTapDetector(doubleTapWindow: 0.35, maxHold: 0.5)
        _ = d.feed(down(0))
        XCTAssertEqual(d.feed(up(0.25)), .tap(sincePrevious: nil))
        _ = d.feed(down(0.875))
        XCTAssertEqual(d.feed(up(1.0)), .tap(sincePrevious: 0.75))   // too slow for a double tap
        _ = d.feed(down(1.125))
        XCTAssertEqual(d.feed(up(1.25)), .doubleTap)
        // Fn used with another key is not reported at all.
        _ = d.feed(down(2.0))
        _ = d.feed(key(2.01, code: 123, fn: true))
        XCTAssertEqual(d.feed(up(2.05)), .none)
    }
}
