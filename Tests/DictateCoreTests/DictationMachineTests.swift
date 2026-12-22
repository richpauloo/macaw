import XCTest
@testable import DictateCore

final class DictationMachineTests: XCTestCase {
    private func hasDeliver(_ cs: [Command]) -> String? {
        for c in cs { if case .deliver(let t) = c { return t } }
        return nil
    }

    func testHappyPath() {
        var m = DictationMachine()
        let start = m.toggle()
        XCTAssertEqual(m.phase, .recording)
        XCTAssertEqual(start.first, .startRecording(1))
        let stop = m.toggle()
        XCTAssertEqual(m.phase, .finishing)
        XCTAssertTrue(stop.contains(.stopRecording))
        XCTAssertTrue(stop.contains(.finalize(1)))
        let fin = m.finalTranscript(id: 1, text: "  hello world \n")
        XCTAssertEqual(hasDeliver(fin), "hello world")
        XCTAssertTrue(fin.contains(.hideHUD))
        XCTAssertEqual(m.phase, .delivering)
        _ = m.delivered()
        XCTAssertEqual(m.phase, .idle)
    }

    func testEachDictationGetsANewNumber() {
        var m = DictationMachine()
        _ = m.toggle(); _ = m.cancel()
        XCTAssertEqual(m.toggle().first, .startRecording(2))
    }

    func testStaleResultIsIgnored() {
        var m = DictationMachine()
        _ = m.toggle(); _ = m.cancel()          // dictation 1 cancelled
        _ = m.toggle(); _ = m.toggle()          // dictation 2 finishing
        XCTAssertEqual(m.finalTranscript(id: 1, text: "old"), [])
        XCTAssertEqual(m.phase, .finishing)
        XCTAssertEqual(hasDeliver(m.finalTranscript(id: 2, text: "new")), "new")
    }

    func testResultWhileRecordingIsIgnored() {
        var m = DictationMachine()
        _ = m.toggle()
        XCTAssertEqual(m.finalTranscript(id: 1, text: "x"), [])
        XCTAssertEqual(m.phase, .recording)
    }

    func testEmptyTranscriptPastesNothing() {
        var m = DictationMachine()
        _ = m.toggle(); _ = m.toggle()
        let cs = m.finalTranscript(id: 1, text: "   ")
        XCTAssertNil(hasDeliver(cs))
        XCTAssertEqual(m.phase, .idle)
    }

    func testCancelWhileRecordingStopsMicAndAbandons() {
        var m = DictationMachine()
        _ = m.toggle()
        let cs = m.cancel()
        XCTAssertTrue(cs.contains(.stopRecording))
        XCTAssertTrue(cs.contains(.abandon(1)))
        XCTAssertTrue(cs.contains(.hideHUD))
        XCTAssertEqual(m.phase, .idle)
    }

    func testCancelWhileFinishing() {
        var m = DictationMachine()
        _ = m.toggle(); _ = m.toggle()
        let cs = m.cancel()
        XCTAssertFalse(cs.contains(.stopRecording))
        XCTAssertTrue(cs.contains(.abandon(1)))
        XCTAssertEqual(m.finalTranscript(id: 1, text: "late"), [])
    }

    func testToggleIgnoredWhileFinishing() {
        var m = DictationMachine()
        _ = m.toggle(); _ = m.toggle()
        XCTAssertEqual(m.toggle(), [])
    }

    func testMaxRecordingTranscribesInsteadOfDiscarding() {
        var m = DictationMachine()
        _ = m.toggle()
        let cs = m.timerFired(.maxRecording)
        XCTAssertTrue(cs.contains(.finalize(1)))
        XCTAssertEqual(m.phase, .finishing)
    }

    func testTranscriptTimeout() {
        var m = DictationMachine()
        _ = m.toggle(); _ = m.toggle()
        let cs = m.timerFired(.transcript)
        XCTAssertTrue(cs.contains(.abandon(1)))
        XCTAssertEqual(m.phase, .idle)
        XCTAssertEqual(m.timerFired(.transcript), [])
    }

    func testRecordingFailed() {
        var m = DictationMachine()
        _ = m.toggle()
        let cs = m.recordingFailed("no mic")
        XCTAssertTrue(cs.contains(.notify("no mic")))
        XCTAssertEqual(m.phase, .idle)
    }

    func testFinalFailed() {
        var m = DictationMachine()
        _ = m.toggle(); _ = m.toggle()
        XCTAssertEqual(m.finalFailed(id: 9, reason: "x"), [])
        XCTAssertTrue(m.finalFailed(id: 1, reason: "boom").contains(.notify("boom")))
        XCTAssertEqual(m.phase, .idle)
    }
}
