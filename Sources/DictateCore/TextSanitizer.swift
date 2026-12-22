import Foundation

/// Cleans a transcript before it is pasted into another app.
///
/// A dictation is natural-language text, so anything that is not printable text is
/// removed: terminal control characters (an ESC could end a terminal's bracketed
/// paste and run commands), C1 controls, bidirectional overrides ("Trojan Source"
/// tricks), invisible Unicode tag characters (hidden-text smuggling) and BOMs.
///
/// Line breaks and tabs become single spaces: a dictation is pasted as one line, so a
/// newline can never press Return in a terminal and run what's on the command line.
public enum TextSanitizer {
    /// Upper bound for a single dictation (UTF-8 bytes). Far above any realistic
    /// dictation; it only bounds memory and pastes.
    public static let maxBytes = 200_000

    public enum Outcome: Equatable {
        case text(String)
        case empty
        case tooLong(bytes: Int)
    }

    public static func sanitize(_ input: String) -> Outcome {
        let bytes = input.utf8.count
        if bytes > maxBytes { return .tooLong(bytes: bytes) }

        var out = String.UnicodeScalarView()
        out.reserveCapacity(input.unicodeScalars.count)
        var pendingSpace = false
        for scalar in input.unicodeScalars {
            let v = scalar.value
            if isLineBreakOrTab(v) {
                pendingSpace = true
                continue
            }
            if isRemoved(v) { continue }
            if v == 0x20 {
                pendingSpace = true
                continue
            }
            if pendingSpace {
                if !out.isEmpty { out.append(" ") }
                pendingSpace = false
            }
            out.append(scalar)
        }
        // Other Unicode spaces (no-break, ideographic…) are kept inside the text, not at its ends.
        let text = String(out).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .empty : .text(text)
    }

    /// Characters that become a space: tab, line feed, vertical tab, form feed, carriage
    /// return, next line, and the Unicode line and paragraph separators.
    static func isLineBreakOrTab(_ v: UInt32) -> Bool {
        switch v {
        case 0x09...0x0D, 0x85, 0x2028, 0x2029: return true
        default: return false
        }
    }

    static func isRemoved(_ v: UInt32) -> Bool {
        switch v {
        case 0x00...0x1F, 0x7F: return true           // C0 controls, DEL
        case 0x80...0x9F: return true                 // C1 controls
        case 0x202A...0x202E, 0x2066...0x2069: return true  // bidi embeddings, overrides, isolates
        case 0x061C: return true                      // Arabic letter mark (bidi control)
        case 0xFEFF: return true                      // BOM / zero-width no-break space
        case 0xFFF9...0xFFFB: return true             // interlinear annotation controls
        case 0xE0000...0xE007F: return true           // Unicode tag characters
        default: return false
        }
    }
}
