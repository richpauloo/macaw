import XCTest

/// A tiny property-testing harness: no dependency, deterministic.
///
/// `forAll` runs a property on many random cases. Each case has its own generator
/// seeded from (seed, case number), so a failure message names the case and it
/// repeats exactly. MACAW_PROPERTY_SEED picks another seed, MACAW_PROPERTY_RUNS more cases.
struct Gen: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    /// SplitMix64.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
    mutating func double(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &self) }
    mutating func bool(_ p: Double = 0.5) -> Bool { double(0...1) < p }
    mutating func pick<T>(_ xs: [T]) -> T { xs[int(0...(xs.count - 1))] }

    /// A string mixing ASCII, controls, whitespace, bidi and tag characters, emoji, CJK.
    mutating func string(maxLength: Int = 40) -> String {
        let pools: [[UInt32]] = [
            Array(0x20...0x7E), Array(0x00...0x1F) + [0x7F], Array(0x80...0x9F),
            [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029, 0x20, 0xA0, 0x3000],
            Array(0x202A...0x202E) + Array(0x2066...0x2069) + [0x061C, 0xFEFF, 0xFFF9, 0xFFFA, 0xFFFB],
            Array(0xE0000...0xE007F), [0x1F600, 0x1F469, 0x200D, 0x1F4BB, 0x0301],
            Array(0x4E00...0x4E40), Array(0x0600...0x0620), Array(0x00C0...0x00FF),
        ]
        var s = String.UnicodeScalarView()
        for _ in 0..<int(0...maxLength) {
            if let u = Unicode.Scalar(pick(pick(pools))) { s.append(u) }
        }
        return String(s)
    }

    mutating func words(_ count: ClosedRange<Int>) -> [String] {
        let vocab = ["the", "quick", "brown", "fox", "jumps", "over", "lazy", "dog", "hello", "mac",
                     "dictation", "café", "naïve", "über", "東京", "مرحبا", "42", "x"]
        return (0..<int(count)).map { _ in pick(vocab) }
    }
}

enum PropertyConfig {
    static var seed: UInt64 {
        ProcessInfo.processInfo.environment["MACAW_PROPERTY_SEED"].flatMap(UInt64.init) ?? 20_261_220
    }
    static var runs: Int {
        ProcessInfo.processInfo.environment["MACAW_PROPERTY_RUNS"].flatMap(Int.init) ?? 300
    }
}

extension XCTestCase {
    /// Run `property` on `runs` random cases; stop at the first failing case.
    func forAll(_ runs: Int = PropertyConfig.runs, file: StaticString = #filePath, line: UInt = #line,
                _ property: (inout Gen) throws -> Void) rethrows {
        let seed = PropertyConfig.seed
        for i in 0..<runs {
            var gen = Gen(seed: seed &* 1_000_003 &+ UInt64(i))
            let before = testRun?.failureCount ?? 0
            try property(&gen)
            if (testRun?.failureCount ?? 0) > before {
                XCTFail("property failed on case \(i) (MACAW_PROPERTY_SEED=\(seed))", file: file, line: line)
                return
            }
        }
    }
}
