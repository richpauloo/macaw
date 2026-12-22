import Foundation

/// One keyboard event, reduced to what the double-tap detector needs.
public struct KeySample: Equatable {
    public enum Kind: Equatable { case flagsChanged, keyDown }

    public var kind: Kind
    public var keyCode: UInt16
    /// The Fn/Globe modifier is down.
    public var fn: Bool
    /// Command, Option, Control or Shift is down.
    public var otherModifiers: Bool
    /// Seconds on a monotonic clock.
    public var time: TimeInterval

    public init(kind: Kind, keyCode: UInt16 = 0, fn: Bool, otherModifiers: Bool = false, time: TimeInterval) {
        self.kind = kind
        self.keyCode = keyCode
        self.fn = fn
        self.otherModifiers = otherModifiers
        self.time = time
    }
}

/// What one keyboard event meant for the Fn gesture.
public enum FnTapEvent: Equatable {
    case none
    /// A clean tap of Fn alone. `sincePrevious` is the time since the previous clean tap
    /// (too long ago to make a double tap), if there was one.
    case tap(sincePrevious: TimeInterval?)
    case doubleTap
}

/// Recognises a double tap of Fn on its own.
///
/// A tap is Fn pressed and released with no other key or modifier involved and held
/// no longer than `maxHold`. Two taps whose releases are at most `doubleTapWindow`
/// apart make a double tap. Fn+arrow, Fn+F-keys, Fn with Shift and so on never count,
/// and any other key in between resets the sequence.
public struct FnTapDetector {
    /// Key codes the Fn/Globe key itself reports as key-down events.
    public static let fnKeyCodes: Set<UInt16> = [63, 179]

    public var doubleTapWindow: TimeInterval
    public var maxHold: TimeInterval

    public private(set) var fnDown = false
    private var downAt: TimeInterval = 0
    private var spoiled = false
    private var lastTapEnd: TimeInterval?

    public init(doubleTapWindow: TimeInterval = 0.35, maxHold: TimeInterval = 0.5) {
        self.doubleTapWindow = doubleTapWindow
        self.maxHold = maxHold
    }

    public mutating func reset() {
        fnDown = false
        spoiled = false
        lastTapEnd = nil
    }

    /// Feed one event.
    public mutating func feed(_ s: KeySample) -> FnTapEvent {
        switch s.kind {
        case .keyDown:
            if Self.fnKeyCodes.contains(s.keyCode) { return .none }
            if fnDown { spoiled = true }
            lastTapEnd = nil
            return .none

        case .flagsChanged:
            if s.fn {
                if s.otherModifiers {
                    // Fn together with another modifier is a shortcut, not a tap.
                    if fnDown { spoiled = true }
                    lastTapEnd = nil
                    return .none
                }
                if !fnDown {
                    fnDown = true
                    downAt = s.time
                    spoiled = false
                }
                return .none
            }

            guard fnDown else {
                // Some other modifier changed while Fn was up.
                lastTapEnd = nil
                return .none
            }
            fnDown = false
            let held = s.time - downAt
            if spoiled || held < 0 || held > maxHold {
                lastTapEnd = nil
                return .none
            }
            if let last = lastTapEnd, s.time >= last, s.time - last <= doubleTapWindow {
                lastTapEnd = nil
                return .doubleTap
            }
            let since = lastTapEnd.map { s.time - $0 }
            lastTapEnd = s.time
            return .tap(sincePrevious: since)
        }
    }
}
