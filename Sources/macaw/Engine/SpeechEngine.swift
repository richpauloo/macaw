import CryptoKit
import Foundation
import CohereMetal
import DictateCore

/// A loaded transcription engine. Synchronous and not thread-safe: `EngineHost` calls
/// it from one serial queue only.
protocol SpeechEngine: AnyObject {
    var kind: EngineKind { get }
    /// e.g. "Metal (cohere-metal)" or "Python (mps/bfloat16)".
    var label: String { get }
    /// 16 kHz mono samples in [-1, 1).
    func transcribe(_ samples: [Float], language: String, mode: String) throws -> String
    /// Called (on the main queue) if the engine stops by itself: the Python helper exited.
    var onDeath: (() -> Void)? { get set }
    /// Release it for good (stops the helper). `onDeath` isn't called for this.
    func stop()
}

/// A readable description of any error: libraries' `LocalizedError` messages rather
/// than Swift's default (which, for an enum, is just the case name).
func describe(_ error: Error) -> String {
    if let e = error as? CustomStringConvertible, !(error is LocalizedError) { return e.description }
    if let e = error as? LocalizedError, let d = e.errorDescription { return d }
    return (error as NSError).localizedDescription
}

enum EngineError: Error, CustomStringConvertible {
    case unavailable(String)
    case helperFailed(String)
    case helperDied

    var description: String {
        switch self {
        case .unavailable(let why): return why
        case .helperFailed(let why): return "the speech engine failed (\(why))"
        case .helperDied: return "the speech engine stopped"
        }
    }
}

// MARK: Metal

/// cohere-metal, in process. Throws on macOS before 26.
///
/// `compact` runs cohere-metal's 132 MB build of Nano (its `CompactEngine`, from the
/// folder scripts/build-compact-model.sh writes) instead of the standard model.
final class MetalSpeechEngine: SpeechEngine {
    let kind: EngineKind
    let label: String
    var onDeath: (() -> Void)?
    private let run: ([Float], Engine.Mode, String) throws -> String

    init(modelDir: String, compact: Bool = false) throws {
        // cohere-metal compiles its GPU kernels from source files it finds through
        // SwiftPM's `Bundle.module`, which calls fatalError when they're missing. Check
        // first (and that they're the files this app was built with), and fall back.
        if let problem = MetalSpeechEngine.kernelProblem() { throw EngineError.unavailable(problem) }
        let folder = URL(fileURLWithPath: modelDir, isDirectory: true)
        if compact {
            kind = .compact
            label = "Metal, 132 MB model (cohere-metal)"
            let engine = try CompactEngine(folder: folder)   // builds its GPU pipelines as it loads
            run = { try engine.transcribe($0, mode: $1, language: $2).text }
        } else {
            kind = .metal
            label = "Metal (cohere-metal)"
            let engine = try Engine(folder: folder)
            _ = try? engine.keepWarm()   // compile GPU pipelines now, not at the first dictation
            run = { try engine.transcribe($0, mode: $1, language: $2).text }
        }
    }

    func stop() {}

    static let kernelBundleName = "cohere-metal_CohereMetal.bundle"

    /// Why cohere-metal's kernels can't be used, or nil if they can.
    ///
    /// SwiftPM's accessor looks next to the app (`Macaw.app/<bundle>`, which code
    /// signing doesn't allow, so nothing should be there) and then in the folder the
    /// build ran in. scripts/build.sh builds in Macaw's support folder, so that is
    /// stable, and records the kernels' SHA-256 in Info.plist, inside the signature.
    static func kernelProblem() -> String? {
        let fm = FileManager.default
        let beside = Bundle.main.bundleURL.appendingPathComponent(kernelBundleName).path
        if fm.fileExists(atPath: beside) { return "unexpected GPU kernels at \(beside); not using them" }
        let info = Bundle.main.infoDictionary ?? [:]
        if let dir = info["MacawKernelBundle"] as? String, let hashes = info["MacawKernelHashes"] as? [String: String], !hashes.isEmpty {
            for (file, want) in hashes.sorted(by: { $0.key < $1.key }) {
                guard !file.contains("/"), let data = fm.contents(atPath: dir + "/" + file) else {
                    return "cohere-metal's GPU kernels are missing from \(dir) (run ./install.sh again)"
                }
                let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                if got != want { return "cohere-metal's GPU kernels changed since Macaw was built (run ./install.sh again)" }
            }
            return nil
        }
        #if DEBUG
        // `swift run` / `swift build`: the kernels sit in this source tree's .build.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let candidates = ["debug", "release"].map { root.appendingPathComponent(".build/arm64-apple-macosx/\($0)/\(kernelBundleName)").path }
        if candidates.contains(where: { fm.fileExists(atPath: $0 + "/Kernels.metal") }) { return nil }
        #endif
        return "this build doesn't include cohere-metal's GPU kernels (build it with ./install.sh)"
    }

    func transcribe(_ samples: [Float], language: String, mode: String) throws -> String {
        guard samples.count >= 1600 else { return "" }
        return try run(samples, Engine.Mode(rawValue: mode) ?? .clean, language)
    }
}

// MARK: Python helper

/// The same model through PyTorch on the GPU (MPS), in a helper process
/// (Resources/macaw-engine.py) run with the Python from scripts/setup-engine.sh.
/// The helper is offline and isolated (see `HelperProcess`): it reads only the
/// checkpoint already on disk, has no network and none of Macaw's permissions.
final class PythonSpeechEngine: SpeechEngine {
    let kind = EngineKind.python
    private(set) var label = "Python"
    var onDeath: (() -> Void)?
    let helper: HelperProcess
    private var buffer = Data()
    private var nextId = 1

    init(python: String, script: String, paths: Paths, revision: String?, sandbox: Bool = true,
         loadTimeout: TimeInterval = 180) throws {
        var env = [
            "HOME": paths.home,
            "PATH": "/usr/bin:/bin",
            "TMPDIR": FileSafety.realPath(FileSafety.userTempDir()) ?? FileSafety.userTempDir(),
            "HF_HOME": paths.huggingFaceCache,
            "HF_HUB_OFFLINE": "1",
            "TRANSFORMERS_OFFLINE": "1",
            "HF_HUB_DISABLE_TELEMETRY": "1",
            "TOKENIZERS_PARALLELISM": "false",
            "PYTORCH_ENABLE_MPS_FALLBACK": "1",
            "PYTHONUNBUFFERED": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]
        if let revision { env["MACAW_REVISION"] = revision }
        helper = try HelperProcess(executable: python, arguments: ["-I", script], environment: env,
                                   currentDirectory: paths.engineDir, stderrPath: paths.logDir + "/engine.log",
                                   sandbox: sandbox)
        helper.onExit = { [weak self] status in
            logWarn("the Python engine exited (status \(status))")
            self?.onDeath?()
        }
        let watchdog = DispatchWorkItem { [helper] in
            logWarn("the Python engine didn't start in \(Int(loadTimeout)) s; stopping it")
            helper.kill9()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + loadTimeout, execute: watchdog)
        defer { watchdog.cancel() }
        do {
            while true {
                let line = try readLine()
                switch SidecarWire.parse(line) {
                case .ready(let device, _):
                    label = "Python (\(device))"
                    return
                case .error(_, let message):
                    throw EngineError.helperFailed(message)
                default:
                    continue
                }
            }
        } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    func stop() {
        helper.onExit = nil
        helper.terminate()
    }

    func transcribe(_ samples: [Float], language: String, mode: String) throws -> String {
        guard helper.isRunning else { throw EngineError.helperDied }
        let id = nextId
        nextId += 1
        // A helper that hangs is killed, so the engine queue (and every later dictation)
        // isn't stuck behind it. Generous: about 20x slower than an M1 runs.
        let limit = 30 + 4 * Double(samples.count) / 16_000
        let watchdog = DispatchWorkItem { [helper] in
            logWarn("the Python engine didn't answer in \(Int(limit)) s; stopping it")
            helper.kill9()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: watchdog)
        defer { watchdog.cancel() }
        do {
            try helper.stdin.write(contentsOf: SidecarWire.request(id: id, samples: samples, language: language, mode: mode))
        } catch {
            throw EngineError.helperDied
        }
        while true {
            switch SidecarWire.parse(try readLine()) {
            case .text(let rid, let text) where rid == id: return text
            case .error(let rid, let message) where rid == id || rid == nil: throw EngineError.helperFailed(message)
            default: continue   // a stale reply: ignore it
            }
        }
    }

    private func readLine() throws -> Data {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                return Data(line)
            }
            if buffer.count > SidecarWire.maxLine { helper.kill9(); throw EngineError.helperFailed("reply too long") }
            let chunk = helper.stdout.availableData
            if chunk.isEmpty { throw EngineError.helperDied }
            buffer.append(chunk)
        }
    }
}

// MARK: Choosing and hosting

enum EngineFactory {
    static func facts(_ paths: Paths) -> EngineChoice.Facts {
        let fm = FileManager.default
        let snapshot = paths.huggingFaceCache + "/hub/models--CohereLabs--cohere-transcribe-2.0-nano/snapshots"
        return EngineChoice.Facts(
            macOSMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            modelExported: fm.fileExists(atPath: paths.modelDir + "/weights.bin")
                && fm.fileExists(atPath: paths.modelDir + "/index.json"),
            pythonReady: fm.isExecutableFile(atPath: paths.enginePython)
                && fm.fileExists(atPath: snapshot) && helperScript() != nil,
            compactBuilt: fm.fileExists(atPath: paths.compactModelDir + "/weights.compact.bin")
                && fm.fileExists(atPath: paths.compactModelDir + "/compact.json"))
    }

    /// The helper script: in the app bundle, or (debug builds) in the source tree.
    static func helperScript() -> String? {
        let exe = URL(fileURLWithPath: FileSafety.selfExecutablePath())
        let bundled = exe.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/macaw-engine.py").path
        if FileManager.default.fileExists(atPath: bundled) { return bundled }
        #if DEBUG
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/macaw-engine.py").path
        if FileManager.default.fileExists(atPath: source) { return source }
        #endif
        return nil
    }

    /// The Hub revision the exported bundle came from, so the helper loads the same weights.
    static func modelRevision(_ paths: Paths) -> String? {
        guard let data = FileManager.default.contents(atPath: paths.modelDir + "/index.json"),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let config = obj["config"] as? [String: Any],
              let rev = config["revision"] as? String,
              rev.count == 40, rev.allSatisfy(\.isHexDigit) else { return nil }
        return rev
    }

    /// Why the Python environment shouldn't be run, or nil. It must be yours (or the
    /// system's) and writable by no one else: Macaw runs it for every dictation.
    static func pythonProblem(_ paths: Paths) -> String? {
        let venv = paths.engineDir + "/venv"
        var checks = [paths.engineDir, venv, venv + "/bin"]
        if let python = FileSafety.realPath(paths.enginePython) { checks.append(python) }
        if let lib = try? FileManager.default.contentsOfDirectory(atPath: venv + "/lib") {
            checks += lib.filter { $0.hasPrefix("python") }.map { venv + "/lib/\($0)/site-packages" }
        }
        for path in checks {
            if let why = FileSafety.notPrivatelyWritable(path) { return "the Python engine isn't safe to run: \(why)" }
        }
        return nil
    }

    /// Start one engine of `kind`. Slow (seconds).
    static func start(_ kind: EngineKind, paths: Paths) throws -> SpeechEngine {
        switch kind {
        case .compact:
            return try MetalSpeechEngine(modelDir: paths.compactModelDir, compact: true)
        case .metal:
            return try MetalSpeechEngine(modelDir: paths.modelDir)
        case .python:
            guard let script = helperScript() else { throw EngineError.unavailable("the Python engine's script is missing") }
            if let problem = pythonProblem(paths) { throw EngineError.unavailable(problem) }
            do {
                return try PythonSpeechEngine(python: paths.enginePython, script: script, paths: paths,
                                              revision: modelRevision(paths))
            } catch EngineError.helperDied {
                // A sandbox that this macOS no longer accepts would stop it at once. Run it
                // without, rather than not at all; `macaw doctor` shows this.
                logWarn("the Python engine stopped while loading in its sandbox; trying once without the sandbox")
                let e = try PythonSpeechEngine(python: paths.enginePython, script: script, paths: paths,
                                               revision: modelRevision(paths), sandbox: false)
                logWarn("the Python engine runs only without its sandbox on this Mac")
                return e
            }
        }
    }

    /// The self-test clip and the sentence spoken in it (made by scripts/build.sh).
    static func selfTestClip() -> (samples: [Float], text: String)? {
        guard let path = Bundle.main.path(forResource: "selftest", ofType: "wav"),
              let samples = try? AudioLoader.load16kMono(path: path), samples.count > 16_000 else { return nil }
        let text = Bundle.main.object(forInfoDictionaryKey: "MacawSelfTestText") as? String ?? SelfTest.sentence
        return (samples, text)
    }

    /// Transcribe the self-test clip. nil if this build has no clip.
    static func runSelfTest(_ engine: SpeechEngine) -> (passed: Bool, heard: String, ms: Int)? {
        guard let clip = selfTestClip() else { return nil }
        let t0 = Date()
        let heard: String
        do {
            heard = try engine.transcribe(clip.samples, language: "en", mode: "clean")
        } catch {
            heard = "(error: \(describe(error)))"
        }
        return (SelfTest.passes(expected: clip.text, heard: heard), heard, Int(Date().timeIntervalSince(t0) * 1000))
    }

    /// Load the best engine the setting allows that passes the self-test. Slow (seconds):
    /// call off the main thread. If the only engine left fails the self-test it is used
    /// anyway, with a warning, rather than leaving you with none.
    static func load(setting: String, model: String, paths: Paths) throws -> SpeechEngine {
        let facts = facts(paths)
        if let note = EngineChoice.modelNote(setting: setting, model: model, facts: facts) { logInfo(note) }
        let (order, problem) = EngineChoice.order(setting: setting, model: model, facts: facts)
        var lastError: Error = EngineError.unavailable(problem ?? "no engine available")
        for (index, kind) in order.enumerated() {
            let engine: SpeechEngine
            do {
                engine = try start(kind, paths: paths)
            } catch {
                logWarn("the \(kind.rawValue) engine could not start: \(describe(error))")
                lastError = error
                continue
            }
            guard let test = runSelfTest(engine) else { return engine }
            if test.passed {
                logInfo("\(engine.label) passed its self-test (\(test.ms) ms)")
                return engine
            }
            // The self-test sentence is synthetic, not a dictation: safe to log.
            logWarn("\(engine.label) failed its self-test: heard \"\(test.heard.prefix(120))\"")
            if index == order.count - 1 {
                logWarn("using \(engine.label) anyway: no other engine is available")
                return engine
            }
            engine.stop()
            lastError = EngineError.unavailable("\(engine.label) failed its self-test")
        }
        throw lastError
    }
}

/// Owns the engine and runs every transcription on one serial queue. Its API is used
/// from the main thread; completions come back on the main thread.
final class EngineHost {
    enum State: Equatable {
        case unloaded, loading, ready(String), failed(String)
    }

    private(set) var state: State = .unloaded {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    var onStateChange: ((State) -> Void)?
    var isReady: Bool { if case .ready = state { return true } else { return false } }
    /// Reload by itself if the engine stops unexpectedly (at most 3 times in 10 minutes).
    var autoReload = false

    private let queue = DispatchQueue(label: "macaw.engine", qos: .userInitiated)
    private var engine: SpeechEngine?          // only touched on `queue`
    private let paths: Paths
    private var setting = "auto"
    private var model = "standard"
    private var generation = 0                 // main thread: bumped by every unload
    private var reloads: [Date] = []

    init(paths: Paths) { self.paths = paths }

    /// Start loading in the background (no-op if loaded or loading with the same settings).
    func load(setting: String, model: String) {
        if setting != self.setting || model != self.model { unload() }
        self.setting = setting
        self.model = model
        switch state {
        case .loading, .ready: return
        case .unloaded, .failed: break
        }
        state = .loading
        let gen = generation
        queue.async { [weak self] in self?.loadOnQueue(setting: setting, model: model, generation: gen) }
    }

    func unload() {
        generation += 1
        queue.async { [weak self] in
            self?.engine?.stop()
            self?.engine = nil
        }
        state = .unloaded
    }

    func transcribe(_ samples: [Float], language: String, mode: String,
                    completion: @escaping (Result<String, Error>) -> Void) {
        if case .unloaded = state { load(setting: setting, model: model) }
        if case .failed = state { load(setting: setting, model: model) }
        let gen = generation
        queue.async { [weak self] in
            guard let self else { return }
            let result: Result<String, Error>
            if self.engine == nil { self.loadOnQueue(setting: self.setting, model: self.model, generation: gen) }
            if let engine = self.engine {
                let t0 = Date()
                result = Result { try engine.transcribe(samples, language: language, mode: mode) }
                if case .failure(let e) = result {
                    logWarn("transcription failed: \(describe(e))")
                    if case EngineError.helperDied = e { self.dropOnQueue(engine) }
                } else {
                    logDebug(String(format: "transcribed %.1f s of audio in %.0f ms",
                                    Double(samples.count) / 16_000, Date().timeIntervalSince(t0) * 1000))
                }
            } else {
                result = .failure(EngineError.unavailable("the speech engine isn't available"))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// The engine stopped working: forget it, and reload if allowed.
    private func dropOnQueue(_ dead: SpeechEngine) {
        guard engine === dead else { return }
        engine = nil
        dead.stop()
        DispatchQueue.main.async {
            if case .ready = self.state { self.state = .unloaded }
            self.reloadSoon()
        }
    }

    private func reloadSoon() {
        guard autoReload, state == .unloaded else { return }
        let now = Date()
        reloads = reloads.filter { now.timeIntervalSince($0) < 600 }
        guard reloads.count < 3 else {
            logWarn("the speech engine keeps stopping; not reloading it by itself (it loads again at your next dictation)")
            return
        }
        reloads.append(now)
        logInfo("reloading the speech engine")
        After.run(2) { [weak self] in
            guard let self, self.state == .unloaded else { return }
            self.load(setting: self.setting, model: self.model)
        }
    }

    private func loadOnQueue(setting: String, model: String, generation gen: Int) {
        if engine != nil { return }
        let t0 = Date()
        do {
            let e = try EngineFactory.load(setting: setting, model: model, paths: paths)
            e.onDeath = { [weak self, weak e] in
                guard let self, let e else { return }
                self.queue.async { self.dropOnQueue(e) }
            }
            engine = e
            let label = e.label
            logInfo(String(format: "speech engine ready: %@ (%.1f s)", label, Date().timeIntervalSince(t0)))
            DispatchQueue.main.async {
                // Unloaded while this was loading: drop it.
                guard gen == self.generation else {
                    self.queue.async { if self.engine === e { self.engine = nil; e.stop() } }
                    return
                }
                self.state = .ready(label)
            }
        } catch {
            let why = describe(error)
            logWarn("no speech engine: \(why)")
            DispatchQueue.main.async { if gen == self.generation { self.state = .failed(why) } }
        }
    }
}
