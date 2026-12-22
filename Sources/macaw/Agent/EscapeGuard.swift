import AppKit

/// While the dictation window is showing, Escape cancels the dictation. This holds the
/// Escape key back so it doesn't also reach the app you're in, where it might stop a
/// running command, close a dialog or leave insert mode.
///
/// Unlike the Fn listener (`FnEventTap`, listen-only, always on), this tap can hold an
/// event back, so it is kept as small as possible:
///   - it exists only while you dictate (and a moment after, to also catch the key's
///     release), and is removed otherwise;
///   - it holds back plain Escape (no Command, Option, Control or Shift) and nothing
///     else: every other event is passed on unchanged;
///   - it runs on its own thread, so a busy agent can never slow your typing;
///   - if macOS refuses it, Escape still cancels, but also reaches your app.
/// Needs Accessibility (which Macaw has, to paste).
final class EscapeGuard {
    /// Called on the main thread when Escape is pressed.
    var onEscape: (() -> Void)?

    fileprivate final class Context {
        let notify: () -> Void
        var port: CFMachPort?
        init(notify: @escaping () -> Void) { self.notify = notify }
    }

    private var runLoop: CFRunLoop?
    private var teardown: DispatchWorkItem?

    var isActive: Bool { runLoop != nil }

    /// Start holding Escape back. Returns false if macOS refused.
    @discardableResult
    func start() -> Bool {
        teardown?.cancel()
        teardown = nil
        if runLoop != nil { return true }

        let context = Context(notify: { [weak self] in
            DispatchQueue.main.async { self?.onEscape?() }
        })
        let refcon = Unmanaged.passRetained(context).toOpaque()
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: escapeGuardCallback, userInfo: refcon) else {
            Unmanaged<Context>.fromOpaque(refcon).release()
            return false
        }
        context.port = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)

        var loop: CFRunLoop?
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
            // Stopped: no callback can run any more.
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
            Unmanaged<Context>.fromOpaque(refcon).release()
        }
        thread.name = "macaw escape guard"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = loop
        return true
    }

    /// Stop holding Escape back, after a moment: an Escape that cancelled the
    /// dictation is still being released, and its release shouldn't reach your app alone.
    func stop(after delay: TimeInterval = 0.6) {
        guard runLoop != nil, teardown == nil else { return }
        let item = DispatchWorkItem { [weak self] in self?.stopNow() }
        teardown = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func stopNow() {
        teardown?.cancel()
        teardown = nil
        guard let loop = runLoop else { return }
        runLoop = nil
        // Runs on the guard's own thread once its run loop is running, so this can't
        // race with the thread starting up.
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(loop) }
        CFRunLoopWakeUp(loop)
    }
}

private func escapeGuardCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let context = Unmanaged<EscapeGuard.Context>.fromOpaque(refcon).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        if let port = context.port { CGEvent.tapEnable(tap: port, enable: true) }
        return Unmanaged.passUnretained(event)
    case .keyDown, .keyUp:
        let isEscape = event.getIntegerValueField(.keyboardEventKeycode) == Int64(Keyboard.escape)
        let plain = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
        let ours = event.getIntegerValueField(.eventSourceUserData) == Keyboard.marker
        guard isEscape, plain, !ours else { return Unmanaged.passUnretained(event) }
        if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            context.notify()
        }
        return nil     // held back: Escape was for the dictation, not for your app
    default:
        return Unmanaged.passUnretained(event)
    }
}
