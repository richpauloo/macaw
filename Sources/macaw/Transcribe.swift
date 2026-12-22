import AppKit
import CohereMetal
import DictateCore

/// `macaw transcribe <file>`: the agent's engine and live-text path, without the
/// microphone or the menu bar. Prints text to stdout and timings to stderr.
enum TranscribeCommand {
    static func run(_ args: [String]) -> Int32 {
        var file: String?
        var engineSetting: String?
        var modelSetting: String?
        var liveMode = false
        var speed = 1.0
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--engine": i += 1; engineSetting = i < args.count ? args[i] : nil
            case "--model": i += 1; modelSetting = i < args.count ? args[i] : nil
            case "--live": liveMode = true
            case "--speed": i += 1; speed = i < args.count ? Double(args[i]) ?? 1 : 1
            default: file = args[i]
            }
            i += 1
        }
        guard let file else { fputs("usage: macaw transcribe <audio file> [--engine auto|metal|python] [--model standard|compact] [--live [--speed N]]\n", stderr); return 64 }
        let paths = Paths.current()
        try? FileSafety.ensurePrivateDirectory(paths.logDir)
        Log.shared.open(path: paths.logDir + "/transcribe.log", mirrorToStderr: false)
        let config = Config.load(path: paths.configFile).config
        let setting = engineSetting ?? config.engine
        guard Config.engines.contains(setting) else { fputs("--engine must be auto, metal or python\n", stderr); return 64 }
        let model = modelSetting ?? config.model
        guard Config.models.contains(model) else { fputs("--model must be standard or compact\n", stderr); return 64 }

        let samples: [Float]
        do {
            samples = try AudioLoader.load16kMono(path: file)
        } catch {
            fputs("could not read \(file): \(error)\n", stderr)
            return 1
        }
        let host = EngineHost(paths: paths)
        var exitCode: Int32 = 0
        let t0 = Date()
        host.onStateChange = { state in
            switch state {
            case .ready(let label): fputs(String(format: "engine: %@ (loaded in %.1f s)\n", label, Date().timeIntervalSince(t0)), stderr)
            case .failed(let why): fputs("engine: \(why)\n", stderr); exitCode = 1; exit(1)
            default: break
            }
        }
        host.load(setting: setting, model: model)

        if !liveMode {
            host.transcribe(samples, language: config.language, mode: config.mode) { result in
                switch result {
                case .success(let text):
                    fputs(String(format: "%.1f s of audio in %.0f ms (including load)\n", Double(samples.count) / 16_000,
                                 Date().timeIntervalSince(t0) * 1000), stderr)
                    print(text)
                case .failure(let e):
                    fputs("failed: \(describe(e))\n", stderr); exitCode = 1
                }
                exit(exitCode)
            }
            RunLoop.main.run()
            return exitCode
        }

        // Live: wait for the engine, then play the file into the live-text path.
        let live = LiveTranscriber(host: host)
        live.language = config.language
        live.mode = config.mode
        live.interval = config.previewInterval > 0 ? config.previewInterval : 1
        var start = Date()
        live.onUpdate = { _, stable, tentative in
            let at = Date().timeIntervalSince(start) * speed
            print(String(format: "[%5.1fs] %@\u{001B}[2m%@%@\u{001B}[0m", at, stable, stable.isEmpty ? "" : " ", tentative))
            fflush(stdout)
        }
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { t in
            guard host.isReady else { return }
            t.invalidate()
            start = Date()
            let playback = FilePlayback(samples, speed: speed)
            live.begin(id: 1, source: playback)
            Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t2 in
                guard playback.isFinished else { return }
                t2.invalidate()
                let stopped = Date()
                live.finish { result in
                    switch result {
                    case .success(let text):
                        fputs(String(format: "final text %.0f ms after the audio ended\n", Date().timeIntervalSince(stopped) * 1000), stderr)
                        print("FINAL: \(text)")
                    case .failure(let e):
                        fputs("failed: \(describe(e))\n", stderr); exitCode = 1
                    }
                    exit(exitCode)
                }
            }
        }
        RunLoop.main.run()
        return exitCode
    }
}

#if DEBUG
/// Debug builds only: render the dictation window to a PNG.
enum HUDPreview {
    static func run(_ args: [String]) {
        let out = args.first ?? "hud.png"
        _ = NSApplication.shared
        let hud = HUD(config: Config().hud)
        hud.setStatus(.listening, engine: "Python (mps/bfloat16)")
        hud.setMeter(level: 0.45, elapsed: 14)
        hud.setText(stable: "Hello there, this is a quick test of local dictation, running entirely on my Mac.",
                    tentative: "No network at all, and the text shows up as I")
        hud.snapshot(to: out)
        print("wrote \(out)")
    }
}
#endif
