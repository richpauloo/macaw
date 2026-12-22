import AppKit
import DictateCore

/// "Change Shortcut…": a small window that takes the next key combination you press as
/// the dictation shortcut. It saves right away; Return or Esc closes it.
final class ShortcutWindow: NSObject, NSWindowDelegate {
    struct Actions {
        /// Use this shortcut. Returns why it couldn't be, or nil when saved.
        var pick: (Shortcut) -> String?
        /// Turn the fn double tap on or off. Returns why it couldn't be, or nil when saved.
        var setFnDoubleTap: (Bool) -> String?
        var closed: () -> Void
    }

    private let actions: Actions
    private var window: NSWindow?
    private var monitor: Any?
    private var previousApp: NSRunningApplication?
    private let keys = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let fnBox = NSButton(checkboxWithTitle: "Double-tap fn also starts and stops dictating", target: nil, action: nil)

    var isOpen: Bool { window != nil }

    init(actions: Actions) {
        self.actions = actions
        super.init()
    }

    func show(current: Shortcut?, fnDoubleTap: Bool) {
        if window == nil { build() }
        show(current)
        fnBox.state = fnDoubleTap ? .on : .off
        say("Press the keys you want, for example ⌃⌥Space or F5.", tone: .secondaryLabelColor)
        if previousApp == nil, let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != getpid() { previousApp = front }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        startListening()
    }

    func close() { window?.close() }

    // MARK: Building

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 230),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Dictation Shortcut"
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.delegate = self

        let intro = NSTextField(wrappingLabelWithString: "Press the shortcut you want to use to start and stop dictating.")
        intro.alignment = .center
        intro.textColor = .secondaryLabelColor

        keys.font = .systemFont(ofSize: 30, weight: .medium)
        keys.alignment = .center
        let well = NSView()
        well.wantsLayer = true
        well.layer?.cornerRadius = 10
        well.layer?.borderWidth = 2
        well.layer?.borderColor = NSColor.controlAccentColor.cgColor
        well.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        keys.translatesAutoresizingMaskIntoConstraints = false
        well.addSubview(keys)

        message.alignment = .center
        message.font = .systemFont(ofSize: 11)

        fnBox.target = self
        fnBox.action = #selector(fnToggled)
        fnBox.toolTip = "Needs Input Monitoring, and Keyboard › Press 🌐 key to › Do Nothing"

        let reset = NSButton(title: "Use ⌃.", target: self, action: #selector(useStandard))
        let done = NSButton(title: "Done", target: self, action: #selector(finish))
        done.keyEquivalent = "\r"
        let buttons = NSStackView(views: [reset, NSView(), done])
        buttons.distribution = .fill

        let stack = NSStackView(views: [intro, well, message, fnBox, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        w.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            intro.widthAnchor.constraint(equalToConstant: 320),
            message.widthAnchor.constraint(equalToConstant: 320),
            well.widthAnchor.constraint(equalToConstant: 220),
            well.heightAnchor.constraint(equalToConstant: 58),
            keys.centerXAnchor.constraint(equalTo: well.centerXAnchor),
            keys.centerYAnchor.constraint(equalTo: well.centerYAnchor),
            buttons.widthAnchor.constraint(equalToConstant: 340),
        ])
        window = w
    }

    // MARK: Keys

    private func startListening() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// True if the key press was taken (as a shortcut, or to close the window).
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: Shortcut.Modifiers = []
        if flags.contains(.control) { mods.insert(.control) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.command) { mods.insert(.command) }
        if mods.isEmpty {
            switch Int(event.keyCode) {
            case 0x35: close(); return true                    // Esc
            case 0x24, 0x4C: finish(); return true              // Return, Enter
            default: break
            }
        }
        if mods == [.command], event.keyCode == 0x0D || event.keyCode == 0x0C {   // ⌘W, ⌘Q
            close()
            return true
        }
        guard !event.isARepeat else { return true }
        let s = Shortcut(keyCode: event.keyCode, modifiers: mods)
        if let problem = s.problem {
            say(problem, tone: .systemOrange)
            return true
        }
        apply(s)
        return true
    }

    private func apply(_ s: Shortcut) {
        if let why = actions.pick(s) {
            say(why, tone: .systemOrange)
        } else {
            show(s)
            say("Saved. Press \(Keyboard.display(s)) in any app to dictate.", tone: .secondaryLabelColor)
        }
    }

    private func show(_ s: Shortcut?) {
        keys.attributedStringValue = NSAttributedString(string: s.map(Keyboard.display) ?? "—", attributes: [
            .font: NSFont.systemFont(ofSize: 30, weight: .medium), .kern: 6, .foregroundColor: NSColor.labelColor])
    }

    private func say(_ text: String, tone: NSColor) {
        message.stringValue = text
        message.textColor = tone
    }

    @objc private func useStandard() { apply(.standard) }

    @objc private func finish() { close() }

    @objc private func fnToggled() {
        let on = fnBox.state == .on
        if let why = actions.setFnDoubleTap(on) {
            fnBox.state = on ? .off : .on
            say(why, tone: .systemOrange)
        } else {
            say(on ? "fn double tap is on. If it does nothing, Macaw's menu says what to allow."
                   : "fn double tap is off.", tone: .secondaryLabelColor)
        }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        stopListening()
        actions.closed()
        previousApp?.activate()
        previousApp = nil
    }

    #if DEBUG
    /// Debug builds only: draw the window's contents (without showing it) to a PNG.
    func snapshot(current: Shortcut, fnDoubleTap: Bool, to path: String) {
        if window == nil { build() }
        show(current)
        fnBox.state = fnDoubleTap ? .on : .off
        say("Press the keys you want, for example ⌃⌥Space or F5.", tone: .secondaryLabelColor)
        guard let view = window?.contentView else { return }
        window?.appearance = NSAppearance(named: .aqua)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            FileManager.default.createFile(atPath: path, contents: png, attributes: [.posixPermissions: 0o600])
        }
    }
    #endif
}
