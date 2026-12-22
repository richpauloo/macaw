import Foundation

/// Cuts a growing recording into pieces the model can take, at quiet moments.
///
/// The model transcribes whole clips of up to ~35 s. Live text re-transcribes the
/// uncommitted tail of the recording about once a second; once that tail passes
/// `target` seconds, the quietest moment between `target` and `limit` becomes a cut:
/// the piece before it is transcribed once, for good ("committed"), and only the audio
/// after it is re-transcribed from then on. That keeps every live update short, and at
/// the end only the last piece is left to transcribe.
public struct Segmenter: Equatable {
    public var sampleRate: Int
    /// Start looking for a cut once the tail is this long (seconds).
    public var target: Double
    /// Never let a piece be longer than this (seconds).
    public var limit: Double
    /// Loudness is compared over windows this long (seconds).
    public var window: Double

    public init(sampleRate: Int = 16_000, target: Double = 18, limit: Double = 28, window: Double = 0.1) {
        self.sampleRate = sampleRate
        self.target = target
        self.limit = limit
        self.window = window
    }

    /// Where to cut the audio after `start`, or nil if the tail is still short enough.
    /// With `final`, a tail that fits in one piece is never cut.
    public func nextCut(_ samples: [Float], from start: Int) -> Int? {
        let tail = samples.count - start
        guard tail > Int(target * Double(sampleRate)) else { return nil }
        // A tail that fits within the limit is only cut while it's still growing; the
        // caller asks again as it grows. Cut as soon as a quiet window exists past
        // `target`, so each piece ends in a pause.
        let lo = start + Int(target * Double(sampleRate))
        let hi = min(samples.count, start + Int(limit * Double(sampleRate)))
        let w = max(1, Int(window * Double(sampleRate)))
        guard hi - lo >= w else { return tail > Int(limit * Double(sampleRate)) ? hi : nil }
        var best = lo
        var bestEnergy = Double.infinity
        var i = lo
        while i + w <= hi {
            var e = 0.0
            for j in i..<(i + w) { let s = Double(samples[j]); e += s * s }
            if e < bestEnergy { bestEnergy = e; best = i }
            i += w / 2
        }
        let cut = best + w / 2
        // Before the limit, only cut at a real pause: wait for more audio otherwise.
        let rms = (bestEnergy / Double(w)).squareRoot()
        if samples.count - start < Int(limit * Double(sampleRate)) && rms > Segmenter.pauseLevel {
            return nil
        }
        return cut
    }

    /// RMS below this counts as a pause (about -40 dBFS).
    public static let pauseLevel = 0.01
}

/// Joins transcribed pieces into one text.
public enum TranscriptJoiner {
    public static func join(_ pieces: [String]) -> String {
        pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
