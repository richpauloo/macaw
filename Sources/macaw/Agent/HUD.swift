import AppKit
import DictateCore

/// The floating panel used while dictating.
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The dictation window: what you're saying, as you say it. It never takes focus and
/// lets clicks through, so you stay in your app.
final class HUD {
    enum Status: Equatable {
        case listening
        case loadingModel
        case transcribing
    }

    private let panel: HUDPanel
    private let content = NSView()
    private let dot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let engineLabel = NSTextField(labelWithString: "")
    private let meterTrack = NSView()
    private let meterFill = NSView()
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    private var hud: Config.HUD
    private(set) var isVisible = false
    private var stable = ""
    private var tentative = ""

    private static let background = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    private static let primary = NSColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 1)
    private static let secondary = NSColor(srgbRed: 0.60, green: 0.60, blue: 0.64, alpha: 1)
    private static let accent = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
    private static let pad: CGFloat = 14

    init(config: Config.HUD) {
        hud = config
        panel = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: config.width, height: config.height),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = content
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        content.wantsLayer = true
        content.layer?.backgroundColor = HUD.background.cgColor
        content.layer?.cornerRadius = 12
        content.layer?.masksToBounds = true

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        for l in [statusLabel, timeLabel, engineLabel] {
            l.textColor = HUD.secondary
            l.font = .systemFont(ofSize: 11, weight: .medium)
            l.lineBreakMode = .byTruncatingTail
        }
        statusLabel.textColor = HUD.primary
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        timeLabel.alignment = .right
        engineLabel.alignment = .right

        meterTrack.wantsLayer = true
        meterTrack.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        meterTrack.layer?.cornerRadius = 1.5
        meterFill.wantsLayer = true
        meterFill.layer?.backgroundColor = HUD.accent.cgColor
        meterFill.layer?.cornerRadius = 1.5
        meterTrack.addSubview(meterFill)

        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder

        for v in [dot, statusLabel, timeLabel, engineLabel, meterTrack, scroll] { content.addSubview(v) }
        layout()
        render()
    }

    // MARK: Updates

    func show(config: Config.HUD) {
        apply(config)
        stable = ""
        tentative = ""
        render()
        position()
        panel.orderFrontRegardless()
        isVisible = true
    }

    func hide() {
        panel.orderOut(nil)
        isVisible = false
        // Nothing dictated stays in the window once it's hidden.
        stable = ""
        tentative = ""
        textView.string = ""
    }

    func setText(stable: String, tentative: String) {
        self.stable = stable
        self.tentative = tentative
        render()
    }

    func setStatus(_ status: Status, engine: String?) {
        switch status {
        case .listening:
            statusLabel.stringValue = "Listening"
            dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        case .loadingModel:
            statusLabel.stringValue = "Listening · loading the speech model…"
            dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        case .transcribing:
            statusLabel.stringValue = "Transcribing…"
            dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        }
        engineLabel.stringValue = engine ?? ""
    }

    func setMeter(level: Float, elapsed: TimeInterval) {
        let width = meterTrack.bounds.width * CGFloat(max(0, min(1, level)))
        meterFill.frame = NSRect(x: 0, y: 0, width: width, height: meterTrack.bounds.height)
        let s = Int(elapsed)
        timeLabel.stringValue = String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Drawing

    private func render() {
        let font = NSFont.systemFont(ofSize: CGFloat(hud.fontSize))
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        let out = NSMutableAttributedString()
        if stable.isEmpty && tentative.isEmpty {
            out.append(NSAttributedString(string: "Start speaking…", attributes: [
                .font: font, .foregroundColor: HUD.secondary, .paragraphStyle: para]))
        } else {
            out.append(NSAttributedString(string: stable, attributes: [
                .font: font, .foregroundColor: HUD.primary, .paragraphStyle: para]))
            if !tentative.isEmpty {
                out.append(NSAttributedString(string: (stable.isEmpty ? "" : " ") + tentative, attributes: [
                    .font: font, .foregroundColor: HUD.primary.withAlphaComponent(0.72), .paragraphStyle: para]))
            }
        }
        textView.textStorage?.setAttributedString(out)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        textView.scrollToEndOfDocument(nil)
    }

    private func apply(_ c: Config.HUD) {
        guard c != hud else { return }
        hud = c
        panel.setContentSize(NSSize(width: c.width, height: c.height))
        layout()
    }

    private func layout() {
        let w = CGFloat(hud.width), h = CGFloat(hud.height), p = HUD.pad
        panel.alphaValue = CGFloat(hud.opacity)
        content.frame = NSRect(x: 0, y: 0, width: w, height: h)
        let top = h - p - 14
        dot.frame = NSRect(x: p, y: top + 2, width: 10, height: 10)
        statusLabel.frame = NSRect(x: p + 16, y: top, width: w * 0.5, height: 14)
        timeLabel.frame = NSRect(x: w - p - 44, y: top, width: 44, height: 14)
        engineLabel.frame = NSRect(x: w * 0.5, y: top, width: w * 0.5 - p - 52, height: 14)
        meterTrack.frame = NSRect(x: p, y: top - 10, width: w - 2 * p, height: 3)
        scroll.frame = NSRect(x: p, y: p, width: w - 2 * p, height: top - 18 - p)
        textView.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: scroll.contentSize.height)
        textView.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
    }

    /// Bottom centre of the screen chosen in the settings.
    private func position() {
        let screen: NSScreen? = {
            switch hud.screen {
            case "mouse":
                let p = NSEvent.mouseLocation
                return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }
            case "macos-menu-bar":
                return NSScreen.screens.first
            default:
                if let frame = Focus.focusedWindowFrame() {
                    let mid = NSPoint(x: frame.midX, y: frame.midY)
                    if let s = NSScreen.screens.first(where: { NSMouseInRect(mid, $0.frame, false) }) { return s }
                }
                return NSScreen.main
            }
        }() ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.minY + 16).rounded()))
    }

    #if DEBUG
    /// Debug builds only: draw the window (without putting it on screen) and save it as a PNG.
    func snapshot(to path: String) {
        content.layoutSubtreeIfNeeded()
        content.display()
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            FileManager.default.createFile(atPath: path, contents: png, attributes: [.posixPermissions: 0o600])
        }
    }
    #endif
}
