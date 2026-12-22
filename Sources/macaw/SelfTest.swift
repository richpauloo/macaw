import Foundation
import DictateCore

/// `macaw selftest`: load the speech engine the way the agent does, transcribe the
/// built-in test sentence, and check the Python helper's isolation. Exit status 0 when
/// everything passed.
enum SelfTestCommand {
    static func run(_ args: [String]) -> Int32 {
        var setting: String?
        if let i = args.firstIndex(of: "--engine"), i + 1 < args.count { setting = args[i + 1] }
        let paths = Paths.current()
        try? FileSafety.ensurePrivateDirectory(paths.logDir)
        Log.shared.open(path: paths.logDir + "/selftest.log", mirrorToStderr: false)
        let config = Config.load(path: paths.configFile).config
        let engineSetting = setting ?? config.engine
        // "compact" here means the Metal engine with the 132 MB model, and nothing else.
        guard Config.engines.contains(engineSetting) || engineSetting == EngineKind.compact.rawValue else {
            fputs("--engine must be auto, metal, compact or python\n", stderr); return 64
        }

        var failures = 0
        func check(_ ok: Bool, _ s: String) { print("  \(ok ? "✓" : "✗") \(s)"); if !ok { failures += 1 } }

        print("Macaw \(Product.version) self-test (engine setting: \(engineSetting))")
        guard let clip = EngineFactory.selfTestClip() else {
            print("  ✗ this build has no self-test clip (build it with ./install.sh or scripts/build.sh)")
            return 1
        }
        let facts = EngineFactory.facts(paths)
        if engineSetting == EngineKind.compact.rawValue {
            if facts.macOSMajor < 26 {
                check(false, "the 132 MB model needs the Metal engine, which needs macOS 26 or later")
                return 1
            }
            if !facts.compactBuilt {
                check(false, "the 132 MB model isn't built (run scripts/build-compact-model.sh)")
                return 1
            }
        }
        let t0 = Date()
        let engine: SpeechEngine
        do {
            engine = try EngineFactory.start(engineSetting == "auto"
                ? (EngineChoice.order(setting: "auto", model: config.model, facts: facts).engines.first ?? .python)
                : EngineKind(rawValue: engineSetting)!, paths: paths)
        } catch {
            check(false, "engine didn't load: \(describe(error))")
            Log.shared.flush()
            return 1
        }
        check(true, String(format: "%@ loaded in %.1f s", engine.label, Date().timeIntervalSince(t0)))

        if let python = engine as? PythonSpeechEngine {
            let iso = python.helper.isolation
            let seen = HelperProcess.inspect(pid: python.helper.pid)
            let ownIdentity = seen.responsible.map { $0 == python.helper.pid } ?? iso.ownPrivacyIdentity
            check(ownIdentity, "helper has its own privacy identity (none of Macaw's permissions)")
            check(seen.sandboxed ?? iso.sandboxed, "helper is sandboxed: no network, writes only to temp folders")
        }

        let t1 = Date()
        let heard = (try? engine.transcribe(clip.samples, language: "en", mode: "clean")) ?? ""
        let ms = Int(Date().timeIntervalSince(t1) * 1000)
        let score = SelfTest.score(expected: clip.text, heard: heard)
        check(score >= SelfTest.passScore, String(format: "heard the test sentence (%.0f%% of words, %d ms for %.1f s of audio)",
                                                  score * 100, ms, Double(clip.samples.count) / 16_000))
        print("      said:  \(clip.text)\n      heard: \(heard)")

        let silence = (try? engine.transcribe([Float](repeating: 0, count: 32_000), language: "en", mode: "clean")) ?? "?"
        check(silence.count < 25, "two seconds of silence stays (nearly) empty: \"\(silence)\"")

        engine.stop()
        Log.shared.flush()
        print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
        return failures == 0 ? 0 : 1
    }
}
