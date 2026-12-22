import Foundation

/// Where a dictation is.
public enum Phase: String, Equatable {
    case idle
    /// The microphone is on; the window shows live text.
    case recording
    /// Stopped; the final transcription is running.
    case finishing
    /// Pasting into your app.
    case delivering
}

public enum TimerKind: String, CaseIterable, Equatable {
    /// A recording that runs this long is stopped and transcribed.
    case maxRecording
    /// Give up on the final transcription after this long.
    case transcript
}

/// Side effects the agent carries out, in order.
public enum Command: Equatable {
    /// Turn the microphone on for dictation `id` and show the window.
    case startRecording(Int)
    /// Turn the microphone off (the audio is kept for the final transcription).
    case stopRecording
    /// Transcribe what's left of dictation `id`; reports `finalTranscript` or `finalFailed`.
    case finalize(Int)
    /// Forget dictation `id`: drop its audio, ignore anything still running for it.
    case abandon(Int)
    case hideHUD
    /// Paste into the app you are in, and add to recent dictations (reports `delivered`).
    case deliver(String)
    case startTimer(TimerKind, TimeInterval)
    case cancelTimer(TimerKind)
    /// Tell the user something (menu bar).
    case notify(String)
}

/// The dictation state machine. Pure: events in, commands out, no I/O.
///
/// Every dictation has a number. Live and final results carry the number they were
/// made for, and only the current dictation's are used, so a slow transcription of a
/// cancelled dictation can never be pasted into the next one.
public struct DictationMachine {
    public struct Timing: Equatable {
        public var transcriptTimeout: TimeInterval
        public var maxRecording: TimeInterval
        public init(transcriptTimeout: TimeInterval = 60, maxRecording: TimeInterval = 900) {
            self.transcriptTimeout = transcriptTimeout
            self.maxRecording = maxRecording
        }
        public init(_ c: Config) {
            self.init(transcriptTimeout: c.transcriptTimeout, maxRecording: c.maxRecording)
        }
    }

    public var timing: Timing
    public private(set) var phase: Phase = .idle
    /// The current (or last) dictation's number.
    public private(set) var current = 0

    public init(timing: Timing = Timing()) {
        self.timing = timing
    }

    public var isDictating: Bool { phase != .idle }

    /// The shortcut or the Fn double tap: start, or stop and paste.
    public mutating func toggle() -> [Command] {
        switch phase {
        case .idle:
            current += 1
            phase = .recording
            return [.startRecording(current), .startTimer(.maxRecording, timing.maxRecording)]
        case .recording:
            return finish()
        case .finishing, .delivering:
            return []
        }
    }

    private mutating func finish() -> [Command] {
        phase = .finishing
        return [.cancelTimer(.maxRecording), .stopRecording, .finalize(current),
                .startTimer(.transcript, timing.transcriptTimeout)]
    }

    /// The microphone couldn't be started (or stopped working).
    public mutating func recordingFailed(_ reason: String) -> [Command] {
        guard phase == .recording else { return [] }
        phase = .idle
        return cancelTimers() + [.stopRecording, .abandon(current), .hideHUD, .notify(reason)]
    }

    public mutating func finalTranscript(id: Int, text: String) -> [Command] {
        guard phase == .finishing, id == current else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            phase = .idle
            return cancelTimers() + [.abandon(id), .hideHUD, .notify("No speech was heard; nothing pasted.")]
        }
        phase = .delivering
        return cancelTimers() + [.abandon(id), .hideHUD, .deliver(trimmed)]
    }

    public mutating func finalFailed(id: Int, reason: String) -> [Command] {
        guard phase == .finishing, id == current else { return [] }
        phase = .idle
        return cancelTimers() + [.abandon(id), .hideHUD, .notify(reason)]
    }

    public mutating func timerFired(_ kind: TimerKind) -> [Command] {
        switch (kind, phase) {
        case (.maxRecording, .recording):
            // Locally there's no reason to throw the recording away: transcribe it.
            return finish()
        case (.transcript, .finishing):
            phase = .idle
            return cancelTimers() + [.abandon(current), .hideHUD,
                                     .notify("Transcription took too long. Nothing was pasted.")]
        default:
            return []
        }
    }

    /// Escape, or the screen locked / the Mac is going to sleep / you switched users.
    public mutating func cancel() -> [Command] {
        switch phase {
        case .recording, .finishing:
            let wasRecording = phase == .recording
            phase = .idle
            return cancelTimers() + (wasRecording ? [.stopRecording] : []) + [.abandon(current), .hideHUD]
        case .idle, .delivering:
            return []
        }
    }

    public mutating func delivered() -> [Command] {
        if phase == .delivering { phase = .idle }
        return []
    }

    private func cancelTimers() -> [Command] {
        TimerKind.allCases.map { .cancelTimer($0) }
    }
}
