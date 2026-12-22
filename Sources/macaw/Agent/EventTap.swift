import AppKit
import DictateCore

/// Watches the keyboard for the Fn double tap.
///
/// This is a *listen-only* event tap: it receives copies of key events and cannot
/// delay, change or drop them, so even if this app hangs your keyboard keeps working.
/// Only key codes, modifier flags and timestamps are looked at. Nothing is stored; the
/// only thing logged is that Fn was tapped (never any other key).
final class FnEventTap {
    var detector: FnTapDetector
    var onDoubleTap: (() -> Void)?
    /// A single clean Fn tap (for the log, so a missed double tap can be diagnosed).
    var onTap: ((TimeInterval?) -> Void)?
    var onEscape: (() -> Void)?

    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    init(detector: FnTapDetector) {
        self.detector = detector
    }

    var isRunning: Bool { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    /// Returns false if macOS refused (no Input Monitoring permission yet).
    func start() -> Bool {
        if port != nil { return enable() }
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .listenOnly, eventsOfInterest: mask,
                                          callback: fnTapCallback, userInfo: refcon) else {
            return false
        }
        port = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    @discardableResult
    func enable() -> Bool {
        guard let port else { return false }
        if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
        return CGEvent.tapIsEnabled(tap: port)
    }

    func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        port = nil
        source = nil
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            enable()
            return
        case .flagsChanged, .keyDown:
            break
        default:
            return
        }
        if event.getIntegerValueField(.eventSourceUserData) == Keyboard.marker { return }
        let flags = event.flags
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let sample = KeySample(
            kind: type == .keyDown ? .keyDown : .flagsChanged,
            keyCode: keyCode,
            fn: flags.contains(.maskSecondaryFn),
            otherModifiers: !flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty,
            time: Double(event.timestamp) / 1_000_000_000
        )
        if type == .keyDown && keyCode == Keyboard.escape {
            onEscape?()
        }
        switch detector.feed(sample) {
        case .doubleTap: onDoubleTap?()
        case .tap(let since): onTap?(since)
        case .none: break
        }
    }
}

private func fnTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                           refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<FnEventTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}
