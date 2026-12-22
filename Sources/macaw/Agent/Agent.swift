import AppKit
import AVFoundation
import DictateCore

/// The menu-bar agent: watches for the dictation shortcut and the Fn double tap, records,
/// transcribes on this Mac (cohere-metal, or the Python fallback), shows live text and
/// pastes. All state lives on the main thread.
final class Agent: NSObject, NSApplicationDelegate {
    private let paths = Paths.current()
    private var config = Config()
    private var configWarnings: [String] = []
    private var configStamp = ""
    private var machine = DictationMachine()
    private lazy var engine = EngineHost(paths: paths)
    private let recorder = Recorder()
    private lazy var live = LiveTranscriber(host: engine)
    private var hud: HUD!
    private let paster = Paster()
    private let escapeGuard = EscapeGuard()
    private var tap: FnEventTap!
    private var hotKey: HotKey?
    private var menu: StatusMenu!
    private var shortcutWindow: ShortcutWindow!
    private var recent = RecentClips()
    private var lockFD: Int32 = -1
    private var signalSources: [DispatchSourceSignal] = []

    // Dictation
    private var timers: [TimerKind: Timer] = [:]
    private var meterTimer: Timer?
    private var recordingStarted = Date()

    // Status
    private var ax = false
    private var listen = false
    private var mic: AVAuthorizationStatus = .notDetermined
    private var notice: String?
    private var noticeTimer: Timer?
    private var permissionTimer: Timer?
    private var permissionsAtLaunch: (ax: Bool, listen: Bool)?
    private var restartedForPermissions = false
    private var tapFailureLogged = false

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try FileSafety.ensurePrivateDirectory(paths.supportDir)
            try FileSafety.ensurePrivateDirectory(paths.logDir)
        } catch {
            fputs("Macaw: \(error)\n", stderr)
            exit(1)
        }
        Log.shared.open(path: paths.agentLog, mirrorToStderr: isatty(STDERR_FILENO) != 0)
        guard acquireLock() else {
            logInfo("another Macaw agent is already running; exiting")
            Log.shared.flush()
            exit(0)
        }
        logInfo("Macaw \(Product.version) starting (pid \(getpid()))")
        reloadConfigIfChanged()

        hud = HUD(config: config.hud)
        menu = StatusMenu(actions: .init(
            copyRecent: { [weak self] id in self?.copyRecent(id) },
            clearRecent: { [weak self] in self?.recent.clear(); self?.refresh() },
            reloadEngine: { [weak self] in self?.reloadEngine() },
            changeShortcut: { [weak self] in self?.changeShortcut() },
            restartAgent: { [weak self] in self?.restartAgent() },
            openAccessibility: { [weak self] in self?.requestAccessibility() },
            openInputMonitoring: { [weak self] in self?.requestInputMonitoring() },
            openMicrophone: { [weak self] in self?.requestMicrophone() },
            openKeyboardSettings: { Agent.openURL("x-apple.systempreferences:com.apple.Keyboard-Settings.extension") },
            openLog: { [weak self] in self?.openLog() },
            openConfig: { [weak self] in self?.openConfig() },
            quit: { [weak self] in self?.shutdown() }
        ), onOpen: { [weak self] in
            self?.reloadConfigIfChanged()
            self?.recent.prune(now: Date())
            self?.refresh()
        })

        tap = FnEventTap(detector: FnTapDetector(doubleTapWindow: config.doubleTapWindow, maxHold: config.maxTapHold))
        tap.onDoubleTap = { [weak self] in
            guard let self, self.config.fnDoubleTap else { return }
            self.toggle(via: "Fn double tap")
        }
        shortcutWindow = ShortcutWindow(actions: .init(
            pick: { [weak self] s in self?.setShortcut(s) ?? "Macaw is quitting." },
            setFnDoubleTap: { [weak self] on in self?.setFnDoubleTap(on) ?? "Macaw is quitting." },
            closed: { [weak self] in self?.applyHotKey(); self?.refresh() }))
        tap.onTap = { [weak self] since in
            if let since, let self {
                logInfo(String(format: "Fn tap (%.2fs after the previous one; a double tap needs ≤ %.2fs)", since, self.config.doubleTapWindow))
            }
        }
        tap.onEscape = { [weak self] in self?.escapePressed() }
        escapeGuard.onEscape = { [weak self] in self?.escapePressed() }
        applyHotKey()

        engine.onStateChange = { [weak self] state in self?.engineChanged(state) }
        live.onUpdate = { [weak self] id, stable, tentative in
            guard let self, id == self.machine.current, self.machine.isDictating, self.hud.isVisible else { return }
            self.hud.setText(stable: stable, tentative: tentative)
        }

        observeSystem()
        installSignalHandlers()
        checkPermissions(prompt: true)
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.checkPermissions(prompt: false)
        }
        if config.prestart {
            After.run(0.5) { [weak self] in
                guard let self else { return }
                self.engine.load(setting: self.config.engine, model: self.config.model)
            }
        }
        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cleanUpForExit()
    }

    private func acquireLock() -> Bool {
        lockFD = open(paths.lockFile, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { return false }
        return flock(lockFD, LOCK_EX | LOCK_NB) == 0
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                logInfo("received signal \(sig); shutting down")
                self?.shutdown()
            }
            src.resume()
            signalSources.append(src)
        }
        signal(SIGPIPE, SIG_IGN)
    }

    private func cleanUpForExit() {
        escapeGuard.stopNow()
        recorder.stop()
        recorder.clear()
        engine.unload()      // stops the Python helper, if any
        Log.shared.flush()
    }

    private func shutdown() {
        logInfo("quitting")
        cleanUpForExit()
        exit(0)
    }

    private func reloadConfigIfChanged() {
        var st = stat()
        let stamp = stat(paths.configFile, &st) == 0 ? "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)" : "none"
        guard stamp != configStamp else { return }
        configStamp = stamp
        let old = config
        let (c, warnings) = Config.load(path: paths.configFile)
        config = c
        configWarnings = warnings
        for w in warnings { logWarn("settings: \(w)") }
        machine.timing = DictationMachine.Timing(c)
        tap?.detector.doubleTapWindow = c.doubleTapWindow
        tap?.detector.maxHold = c.maxTapHold
        recent.capacity = c.recentClips
        recent.retention = c.recentRetention
        recent.prune(now: Date())
        live.language = c.language
        live.mode = c.mode
        live.interval = c.previewInterval
        engine.autoReload = c.prestart
        if old.shortcut != c.shortcut { applyHotKey() }
        if old.engine != c.engine || old.model != c.model, engine.state != .unloaded { engine.load(setting: c.engine, model: c.model) }
    }

    /// Register the dictation shortcut (not while you're choosing a new one).
    private func applyHotKey() {
        hotKey?.unregister()
        hotKey = nil
        guard let s = config.shortcut, menu != nil, shortcutWindow?.isOpen != true else { return }
        let name = Keyboard.display(s)
        hotKey = HotKey(s) { [weak self] in self?.toggle(via: "shortcut \(name)") }
        if hotKey == nil { logWarn("could not register the shortcut \(name) (another app may use it)") }
    }

    private var shortcutName: String? { config.shortcut.map(Keyboard.display) }

    private func changeShortcut() {
        reloadConfigIfChanged()
        hotKey?.unregister()
        hotKey = nil
        shortcutWindow.show(current: config.shortcut, fnDoubleTap: config.fnDoubleTap)
    }

    private func setShortcut(_ s: Shortcut) -> String? {
        if let problem = s.problem { return problem }
        guard HotKey.isAvailable(s) else {
            return "\(Keyboard.display(s)) is taken by macOS or another app. Try another."
        }
        if let why = saveSettings(["shortcut": s.json], remove: ["controlPeriod"]) { return why }
        logInfo("dictation shortcut is now \(Keyboard.display(s))")
        return nil
    }

    private func setFnDoubleTap(_ on: Bool) -> String? {
        var set: [String: Any] = ["fnDoubleTap": on]
        if !on && config.shortcut == nil { set["shortcut"] = Shortcut.standard.json }
        if let why = saveSettings(set, remove: ["controlPeriod"]) { return why }
        logInfo("fn double tap \(on ? "on" : "off")")
        if on && !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
        return nil
    }

    /// Change settings in config.json, keeping everything else in it.
    private func saveSettings(_ set: [String: Any], remove: [String]) -> String? {
        let path = paths.configFile
        let current = FileManager.default.contents(atPath: path)
        guard let data = ConfigEdit.apply(set: set, remove: remove, to: current) else {
            return "The settings file isn't valid JSON. Fix or delete it first (menu › Open Settings File)."
        }
        do {
            try FileSafety.writePrivateFile(path, data)
        } catch {
            logWarn("could not save settings: \(error)")
            return "Couldn't save the settings file: \(error)"
        }
        reloadConfigIfChanged()
        refresh()
        return nil
    }

    // MARK: Dictation

    private func toggle(via trigger: String) {
        guard ax else {
            notify("Macaw needs Accessibility permission (menu bar › Grant Accessibility…).")
            return
        }
        switch mic {
        case .authorized:
            break
        case .notDetermined:
            // Asked here, when you mean to dictate, rather than among the prompts at
            // startup (where a keystroke can answer it by accident).
            logInfo("asking for microphone access")
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    logInfo("microphone access \(granted ? "allowed" : "not allowed")")
                    self.checkPermissions(prompt: false)
                    if granted {
                        self.toggle(via: trigger)
                    } else {
                        self.notify("Macaw needs Microphone permission (menu bar › Grant Microphone…).")
                    }
                }
            }
            return
        default:
            notify("Macaw needs Microphone permission (menu bar › Grant Microphone…).")
            return
        }
        if machine.phase == .idle {
            reloadConfigIfChanged()
            if case .failed(let why) = engine.state, EngineChoice.order(setting: config.engine, model: config.model, facts: EngineFactory.facts(paths)).engines.isEmpty {
                notify(why)
                return
            }
        }
        logInfo("\(trigger) (\(machine.phase.rawValue))")
        run(machine.toggle())
    }

    private func escapePressed() {
        guard machine.phase == .recording || machine.phase == .finishing, hud.isVisible else { return }
        logInfo("cancelled with Escape")
        run(machine.cancel())
    }

    private func systemCancel(_ why: String) {
        guard machine.isDictating else { return }
        logInfo("cancelling the dictation: \(why)")
        run(machine.cancel())
    }

    private func run(_ commands: [Command]) {
        for c in commands { execute(c) }
        refresh()
    }

    private func execute(_ command: Command) {
        switch command {
        case .startRecording(let id):
            startRecording(id)
        case .stopRecording:
            recorder.stop()
            meterTimer?.invalidate()
            meterTimer = nil
            if hud.isVisible {
                hud.setMeter(level: 0, elapsed: Date().timeIntervalSince(recordingStarted))
                hud.setStatus(.transcribing, engine: engineLabel)
            }
            logInfo(String(format: "stopped recording (%.1f s)", Double(recorder.count) / 16_000))
        case .finalize(let id):
            live.finish { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let text):
                    switch TextSanitizer.sanitize(text) {
                    case .text(let clean): self.run(self.machine.finalTranscript(id: id, text: clean))
                    case .empty: self.run(self.machine.finalTranscript(id: id, text: ""))
                    case .tooLong: self.run(self.machine.finalFailed(id: id, reason: "The transcript was too long to paste."))
                    }
                case .failure(let error):
                    self.run(self.machine.finalFailed(id: id, reason: "Transcription failed: \(describe(error))"))
                }
            }
        case .abandon(let id):
            live.abandon(id: id)
            if !recorder.isRecording { recorder.clear() }
        case .hideHUD:
            hud.hide()
            meterTimer?.invalidate()
            meterTimer = nil
            escapeGuard.stop()
        case .deliver(let text):
            deliver(text)
        case .startTimer(let kind, let seconds):
            timers[kind]?.invalidate()
            timers[kind] = After.run(seconds) { [weak self] in
                guard let self else { return }
                self.timers[kind] = nil
                self.run(self.machine.timerFired(kind))
            }
        case .cancelTimer(let kind):
            timers[kind]?.invalidate()
            timers[kind] = nil
        case .notify(let message):
            notify(message)
        }
    }

    private func startRecording(_ id: Int) {
        do {
            try recorder.start()
        } catch {
            logWarn("could not start the microphone: \(error)")
            run(machine.recordingFailed("Couldn't start the microphone: \(error)"))
            return
        }
        recordingStarted = Date()
        logInfo("recording (dictation \(id))")
        if !escapeGuard.start() {
            logWarn("could not hold back Escape during the dictation; Escape will also reach your app")
        }
        hud.show(config: config.hud)
        hud.setStatus(engine.isReady ? .listening : .loadingModel, engine: engineLabel)
        hud.setMeter(level: 0, elapsed: 0)
        live.begin(id: id, source: recorder)
        if !engine.isReady { engine.load(setting: config.engine, model: config.model) }
        let t = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            guard let self, self.recorder.isRecording else { return }
            self.hud.setMeter(level: self.recorder.level, elapsed: Date().timeIntervalSince(self.recordingStarted))
        }
        RunLoop.main.add(t, forMode: .common)
        meterTimer = t
    }

    private func deliver(_ text: String) {
        let finish: () -> Void = { [weak self] in
            guard let self else { return }
            self.run(self.machine.delivered())
        }
        recent.add(text, at: Date())
        After.run(config.pasteSettle) { [weak self] in
            guard let self else { return }
            guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else {
                self.paster.copy(text)
                self.notify("There was no app to paste into. The dictation is on the clipboard.")
                finish()
                return
            }
            if AX.isSecureTextField(AX.focusedElement()) {
                logInfo("the cursor is in a password field; not pasting")
                self.notify("Not pasted into a password field. It's under Recent in the menu bar.")
                finish()
                return
            }
            logInfo("pasting \(text.count) characters into \(Focus.describeFrontmost())")
            self.paster.paste(text, keepOnClipboard: self.config.keepOnClipboard,
                              restoreTimeout: self.config.clipboardRestoreTimeout) { result in
                switch result {
                case .pastedAndRestored: logInfo("pasted; clipboard restored")
                case .pastedKept: logInfo("pasted; dictation kept on the clipboard")
                case .notRead: logInfo("the app did not read the paste; dictation left on the clipboard")
                }
                finish()
            }
        }
    }

    // MARK: Engine

    private var engineLabel: String? {
        if case .ready(let label) = engine.state { return label }
        return nil
    }

    private func engineChanged(_ state: EngineHost.State) {
        if hud.isVisible && machine.phase == .recording {
            hud.setStatus(engine.isReady ? .listening : .loadingModel, engine: engineLabel)
        }
        if case .failed(let why) = state { notify("Speech engine: \(why)") }
        refresh()
    }

    private func reloadEngine() {
        if machine.isDictating { run(machine.cancel()) }
        reloadConfigIfChanged()
        engine.unload()
        engine.load(setting: config.engine, model: config.model)
    }

    // MARK: Menu actions

    private func copyRecent(_ id: Int) {
        recent.prune(now: Date())
        guard let clip = recent.clip(id: id) else { return }
        paster.copy(clip.text)
        logInfo("copied a recent dictation (\(clip.text.count) characters) to the clipboard")
    }

    /// Restart this app (e.g. after granting Input Monitoring).
    private func restartAgent() {
        logInfo("restarting Macaw")
        let label = Product.bundleIdentifier
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["kickstart", "-k", "gui/\(getuid())/\(label)"]
            if (try? p.run()) != nil { return }
        }
        let bundle = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; exec /usr/bin/open -n \"$0\"", bundle]
        try? p.run()
        shutdown()
    }

    private func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: paths.agentLog))
    }

    private func openConfig() {
        if !FileManager.default.fileExists(atPath: paths.configFile) {
            let template = """
            {
              "engine": "auto",
              "model": "standard",
              "language": "en",
              "mode": "clean",
              "previewInterval": 1.0,
              "shortcut": { "key": 47, "modifiers": ["control"] },
              "fnDoubleTap": true,
              "recentClips": 5,
              "recentRetention": 3600,
              "keepOnClipboard": false,
              "hud": { "width": 720, "height": 200, "fontSize": 15, "opacity": 1.0, "screen": "main" }
            }

            """
            FileManager.default.createFile(atPath: paths.configFile, contents: Data(template.utf8),
                                           attributes: [.posixPermissions: 0o600])
        }
        let url = URL(fileURLWithPath: paths.configFile)
        if let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    static func openSettings(_ pane: String) {
        openURL("x-apple.systempreferences:com.apple.preference.security?\(pane)")
    }

    static func openURL(_ s: String) {
        if let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }

    // MARK: System

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.systemCancel("the Mac is going to sleep")
        }
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.systemCancel("switched to another user")
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.checkPermissions(prompt: false)
        }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"),
                                                            object: nil, queue: .main) { [weak self] _ in
            self?.systemCancel("the screen locked")
        }
    }

    private func checkPermissions(prompt: Bool) {
        let nowAX = AXIsProcessTrusted()
        let nowListen = CGPreflightListenEventAccess()
        let nowMic = AVCaptureDevice.authorizationStatus(for: .audio)
        let first = permissionsAtLaunch == nil
        if first { permissionsAtLaunch = (nowAX, nowListen) }
        if prompt {
            if !nowAX {
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            }
            if !nowListen && config.fnDoubleTap { _ = CGRequestListenEventAccess() }
            if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        }
        if !tap.isRunning && (nowListen || nowAX) {
            if tap.start() {
                logInfo("listening for the Fn double tap")
                tapFailureLogged = false
            } else {
                if !tapFailureLogged {
                    logWarn("could not start the keyboard listener yet (Input Monitoring)")
                    tapFailureLogged = true
                }
                if let launch = permissionsAtLaunch, !restartedForPermissions,
                   (!launch.ax && nowAX) || (!launch.listen && nowListen) {
                    restartedForPermissions = true
                    logInfo("a permission was granted while running; restarting to apply it")
                    After.run(1) { [weak self] in self?.restartAgent() }
                }
            }
        }
        let nowListening = nowListen || tap.isRunning
        let changed = nowAX != ax || nowListening != listen || nowMic != mic
        if changed || first {
            logInfo("permissions: Accessibility \(nowAX ? "granted" : "missing"), Input Monitoring \(nowListening ? "granted" : "missing"), Microphone \(Agent.describeMic(nowMic))")
        }
        ax = nowAX
        listen = nowListening
        mic = nowMic
        if changed { refresh() }
    }

    private static func describeMic(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "granted"
        case .notDetermined: return "not asked yet"
        case .denied: return "denied"
        case .restricted: return "restricted"
        @unknown default: return "unknown"
        }
    }

    private func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        _ = CGRequestPostEventAccess()
        Agent.openSettings("Privacy_Accessibility")
    }

    private func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        if !tap.isRunning, tap.start() { logInfo("listening for the Fn double tap") }
        Agent.openSettings("Privacy_ListenEvent")
    }

    private func requestMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { [weak self] in
                    logInfo("microphone access \(granted ? "allowed" : "not allowed")")
                    self?.checkPermissions(prompt: false)
                }
            }
        case .authorized:
            break
        default:
            Agent.openSettings("Privacy_Microphone")
        }
    }

    private func fnKeyWarning() -> String? {
        let value = UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int
        return value == 0 ? nil : "Set “Press 🌐 key to” to “Do Nothing”"
    }

    // MARK: Status

    private func notify(_ message: String) {
        logInfo("notice: \(message)")
        notice = message
        noticeTimer?.invalidate()
        noticeTimer = After.run(30) { [weak self] in
            self?.notice = nil
            self?.refresh()
        }
        refresh()
    }

    private static func age(_ date: Date) -> String {
        let s = Int(Date().timeIntervalSince(date))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        return "\(s / 3600) h ago"
    }

    /// How to start (and stop) a dictation right now: "⌃. or fn fn".
    private var startKeys: String {
        let fn = config.fnDoubleTap && listen
        switch (shortcutName, fn) {
        case (let s?, true): return "\(s) or fn fn"
        case (let s?, false): return "press \(s)"
        default: return "double-tap fn"
        }
    }

    private func refresh() {
        guard let menu else { return }
        var m = StatusMenu.Model()
        m.needsAccessibility = !ax
        m.needsInputMonitoring = config.fnDoubleTap && !listen
        m.needsMicrophone = mic == .denied || mic == .restricted
        m.fnKeyWarning = config.fnDoubleTap ? fnKeyWarning() : nil
        m.shortcut = shortcutName
        m.recent = recent.clips.map { .init(id: $0.id, title: RecentClips.menuTitle($0.text), age: Agent.age($0.date)) }
        switch engine.state {
        case .unloaded: m.engine = "not loaded (loads at your first dictation)"
        case .loading: m.engine = "loading…"
        case .ready(let label): m.engine = label
        case .failed: m.engine = "unavailable"
        }
        switch machine.phase {
        case .recording: m.icon = .recording; m.status = "Recording — \(startKeys) to paste, esc to cancel"
        case .finishing: m.icon = .busy; m.status = "Transcribing…"
        case .delivering: m.icon = .busy; m.status = "Pasting…"
        case .idle:
            // Blocking: no Accessibility (no paste), a refused microphone, or no way to start
            // (Fn needs the keyboard listener; Control+period needs nothing). A microphone
            // not asked for yet is fine: it's asked at the first dictation.
            let micBlocked = mic == .denied || mic == .restricted
            if !ax || micBlocked || (!listen && config.shortcut == nil) {
                m.icon = .off
                m.status = "Needs permissions"
            } else {
                switch engine.state {
                case .loading: m.icon = .busy; m.status = "Loading the speech model…"
                case .failed(let why): m.icon = .attention; m.status = why
                default:
                    m.icon = .ready
                    m.status = "Ready — \(startKeys)"
                }
            }
        }
        if let notice {
            m.detail = notice
            if m.icon == .ready { m.icon = .attention }
        } else if !configWarnings.isEmpty {
            m.detail = "Settings file: \(configWarnings.count) problem(s), see log"
        }
        menu.update(m)
    }
}
