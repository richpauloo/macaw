import AppKit
import ApplicationServices

/// Accessibility helpers.
enum AX {
    static func element(_ el: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func string(_ el: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func value(_ el: AXUIElement, _ attribute: String) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    static func pid(_ el: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(el, &pid) == .success ? pid : nil
    }

    static func app(_ pid: pid_t) -> AXUIElement {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 0.5)   // never hang on a busy app
        return el
    }

    static func systemWide() -> AXUIElement {
        let el = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(el, 0.5)
        return el
    }

    static func focusedElement() -> AXUIElement? {
        element(systemWide(), kAXFocusedUIElementAttribute)
    }

    static func isSecureTextField(_ el: AXUIElement?) -> Bool {
        guard let el else { return false }
        return string(el, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)
            || string(el, kAXRoleAttribute) == "AXSecureTextField"
    }
}

enum Focus {
    /// The app receiving keyboard input, and the role of its focused element (for the log).
    static func describeFrontmost() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "no app" }
        let role = AX.focusedElement().flatMap { AX.string($0, kAXRoleAttribute) } ?? "none"
        return "\(app.localizedName ?? "?") (\(role))"
    }

    /// Frame of the frontmost app's focused window, in Cocoa screen coordinates.
    static func focusedWindowFrame() -> CGRect? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let window = AX.element(AX.app(app.processIdentifier), kAXFocusedWindowAttribute) else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        guard let p = AX.value(window, kAXPositionAttribute), AXValueGetValue(p, .cgPoint, &pos),
              let s = AX.value(window, kAXSizeAttribute), AXValueGetValue(s, .cgSize, &size),
              let primary = NSScreen.screens.first else { return nil }
        // Accessibility measures from the top left of the primary screen.
        return CGRect(x: pos.x, y: primary.frame.maxY - pos.y - size.height, width: size.width, height: size.height)
    }
}

/// Main-thread timers that stay alive until they fire.
enum After {
    @discardableResult
    static func run(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> Timer {
        let t = Timer(timeInterval: max(0, seconds), repeats: false) { _ in block() }
        RunLoop.main.add(t, forMode: .common)
        return t
    }
}
