import AppKit
import DictateCore

/// The menu-bar item.
final class StatusMenu: NSObject, NSMenuDelegate {
    enum Icon { case ready, busy, recording, attention, off }

    struct RecentItem {
        var id: Int
        var title: String
        var age: String
    }

    struct Model {
        var icon: Icon = .busy
        var status = "Starting…"
        var detail: String?
        var engine = ""
        var recent: [RecentItem] = []
        var needsAccessibility = false
        var needsInputMonitoring = false
        var needsMicrophone = false
        var fnKeyWarning: String?
        var shortcut: String? = "⌃."
    }

    struct Actions {
        var copyRecent: (Int) -> Void
        var clearRecent: () -> Void
        var reloadEngine: () -> Void
        var changeShortcut: () -> Void
        var restartAgent: () -> Void
        var openAccessibility: () -> Void
        var openInputMonitoring: () -> Void
        var openMicrophone: () -> Void
        var openKeyboardSettings: () -> Void
        var openLog: () -> Void
        var openConfig: () -> Void
        var quit: () -> Void
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let actions: Actions
    private var model = Model()
    private var handlers: [ObjectIdentifier: () -> Void] = [:]
    private let onOpen: () -> Void

    init(actions: Actions, onOpen: @escaping () -> Void) {
        self.actions = actions
        self.onOpen = onOpen
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.toolTip = "Macaw"
        render()
    }

    func update(_ m: Model) {
        model = m
        render()
    }

    private func render() {
        guard let button = item.button else { return }
        let style: ParrotGlyph.Style = {
            switch model.icon {
            case .ready: return .ready
            case .busy: return .busy
            case .recording: return .recording
            case .attention: return .attention
            case .off: return .off
            }
        }()
        button.image = ParrotGlyph.image(style, description: "Macaw: \(model.status)")
        button.toolTip = "Macaw — \(model.status)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        onOpen()
        menu.removeAllItems()
        handlers.removeAll()
        let title = NSMenuItem(title: "Macaw — \(model.status)", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        if let d = model.detail { menu.addItem(disabled(d)) }
        if !model.engine.isEmpty { menu.addItem(disabled("Engine: \(model.engine)")) }
        if let w = model.fnKeyWarning {
            menu.addItem(disabled(w))
            add("Open Keyboard Settings…", actions.openKeyboardSettings)
        }
        if model.needsAccessibility || model.needsInputMonitoring || model.needsMicrophone {
            menu.addItem(.separator())
            if model.needsAccessibility { add("Grant Accessibility…", actions.openAccessibility) }
            if model.needsInputMonitoring { add("Grant Input Monitoring…", actions.openInputMonitoring) }
            if model.needsMicrophone { add("Grant Microphone…", actions.openMicrophone) }
        }

        menu.addItem(.separator())
        let header = disabled("Recent — click to copy")
        menu.addItem(header)
        if model.recent.isEmpty {
            menu.addItem(disabled("    No dictations yet"))
        } else {
            for clip in model.recent {
                let id = clip.id
                let i = add(clip.title, { [actions] in actions.copyRecent(id) })
                i.toolTip = "Copy to the clipboard (\(clip.age))"
                let age = NSAttributedString(string: "  \(clip.age)", attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.menuFont(ofSize: 11)])
                let full = NSMutableAttributedString(string: clip.title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
                full.append(age)
                i.attributedTitle = full
            }
            add("Clear Recent", actions.clearRecent)
        }

        menu.addItem(.separator())
        let change = add("Change Shortcut…", actions.changeShortcut)
        let keys = NSMutableAttributedString(string: "Change Shortcut…", attributes: [.font: NSFont.menuFont(ofSize: 0)])
        keys.append(NSAttributedString(string: "   \(model.shortcut ?? "fn fn only")", attributes: [
            .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.menuFont(ofSize: 0)]))
        change.attributedTitle = keys
        add("Reload Speech Engine", actions.reloadEngine)
        add("Restart Macaw", actions.restartAgent)
        add("Open Settings File", actions.openConfig)
        add("Open Log", actions.openLog)
        menu.addItem(disabled("Version \(Product.version)"))
        add("Quit Macaw", actions.quit)
    }

    private func disabled(_ text: String) -> NSMenuItem {
        let i = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @discardableResult
    private func add(_ title: String, _ handler: @escaping () -> Void, enabled: Bool = true) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(fire(_:)), keyEquivalent: "")
        i.target = self
        i.isEnabled = enabled
        handlers[ObjectIdentifier(i)] = handler
        menu.addItem(i)
        return i
    }

    @objc private func fire(_ sender: NSMenuItem) {
        handlers[ObjectIdentifier(sender)]?()
    }
}
