import AppKit
import AVFoundation
import DictateCore

/// `macaw doctor`: checks the installation, the permissions and the speech engine.
enum Doctor {
    private static var failures = 0

    private static func ok(_ s: String) { print("  ✓ \(s)") }
    private static func warn(_ s: String) { print("  ! \(s)") }
    private static func fail(_ s: String) { failures += 1; print("  ✗ \(s)") }
    private static func hint(_ s: String) { print("      \(s)") }
    private static func info(_ s: String) { print("  · \(s)") }

    static func run() -> Int32 {
        let paths = Paths.current()
        let (config, warnings) = Config.load(path: paths.configFile)
        print("Macaw \(Product.version)")

        print("\nSettings")
        if warnings.isEmpty { ok("settings file fine (or absent: defaults)") }
        for w in warnings { warn(w) }
        info("engine \(config.engine), model \(config.model), language \(config.language), mode \(config.mode), live text every \(config.previewInterval) s")
        info("shortcut \(config.shortcut.map { $0.display() } ?? "none"), fn double tap \(config.fnDoubleTap ? "on" : "off")")

        print("\nPermissions (for the app, as granted in System Settings)")
        AXIsProcessTrusted() ? ok("Accessibility") : warn("Accessibility not granted to this binary (the app may have it)")
        CGPreflightListenEventAccess() ? ok("Input Monitoring") : warn("Input Monitoring not granted to this binary")
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: ok("Microphone")
        case .notDetermined: info("Microphone: asked at your first dictation")
        default: warn("Microphone denied: System Settings › Privacy & Security › Microphone")
        }
        let fn = UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int
        fn == 0 ? ok("“Press 🌐 key to” is “Do Nothing”") : warn("set System Settings › Keyboard › “Press 🌐 key to” › Do Nothing")

        print("\nSpeech engine")
        let facts = EngineFactory.facts(paths)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        info("macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(chip())")
        facts.modelExported ? ok("model exported: \(paths.modelDir)") : warn("model not exported (\(paths.modelDir))")
        if facts.compactBuilt {
            ok("132 MB model built: \(paths.compactModelDir)")
        } else if config.model == "compact" {
            info("132 MB model not built (\(paths.compactModelDir))")
        }
        if let note = EngineChoice.modelNote(setting: config.engine, model: config.model, facts: facts) { info(note) }
        if facts.macOSMajor >= 26 {
            if let problem = MetalSpeechEngine.kernelProblem() {
                warn("Metal engine: \(problem)")
            } else {
                ok("Metal engine (cohere-metal): GPU kernels match this build")
            }
        } else {
            info("Metal engine (cohere-metal) needs macOS 26; the Python engine is used instead")
        }
        if facts.pythonReady {
            if let problem = EngineFactory.pythonProblem(paths) {
                fail(problem)
            } else {
                ok("Python engine ready: \(paths.enginePython)")
            }
            FileManager.default.isExecutableFile(atPath: HelperSandbox.sandboxExec)
                ? ok("the Python helper can be sandboxed (no network)")
                : warn("\(HelperSandbox.sandboxExec) is missing: the Python helper would run without its sandbox")
        } else {
            info("Python engine not set up")
        }
        EngineFactory.selfTestClip() != nil
            ? ok("self-test clip present (macaw selftest)")
            : info("no self-test clip in this build (engines aren't checked on a known sentence)")
        let (order, problem) = EngineChoice.order(setting: config.engine, model: config.model, facts: facts)
        if let problem {
            fail(problem)
        } else {
            ok("will use: \(order.map(\.rawValue).joined(separator: ", then "))")
        }
        if !facts.modelExported || !facts.pythonReady {
            hint("run scripts/setup-engine.sh from the Macaw source folder")
        }
        hint("check it works: macaw selftest · try a file: macaw transcribe some.wav [--live]")

        print(failures == 0 ? "\nNo problems found." : "\n\(failures) problem(s).")
        return failures == 0 ? 0 : 1
    }

    private static func chip() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(cString: buf)
    }
}
