import Foundation

/// The engine self-test: right after loading, an engine transcribes a short known
/// sentence (Resources/selftest.wav, spoken by macOS's `say` when the app is built). An
/// engine that gets it badly wrong (an untested chip, a broken update) isn't used if
/// another engine is available.
public enum SelfTest {
    public static let sentence = "The quick brown fox jumps over the lazy dog."

    /// The fraction (0...1) of the expected words found in `heard`, ignoring case and
    /// punctuation. Order doesn't matter: this checks the engine works, not its accuracy.
    public static func score(expected: String, heard: String) -> Double {
        let want = words(expected)
        guard !want.isEmpty else { return 1 }
        var have: [String: Int] = [:]
        for w in words(heard) { have[w, default: 0] += 1 }
        var found = 0
        for w in want where (have[w] ?? 0) > 0 {
            have[w]! -= 1
            found += 1
        }
        return Double(found) / Double(want.count)
    }

    /// At least this score passes.
    public static let passScore = 0.6

    public static func passes(expected: String, heard: String) -> Bool {
        score(expected: expected, heard: heard) >= passScore
    }

    static func words(_ s: String) -> [String] {
        s.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
    }
}
