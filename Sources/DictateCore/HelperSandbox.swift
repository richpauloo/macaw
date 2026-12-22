import Foundation

/// The macOS sandbox profile the Python helper runs under (`sandbox-exec -p`).
///
/// The helper only needs to read its environment and the model, use the GPU, and talk
/// to Macaw over stdin/stdout. So it gets no network at all (the "audio never leaves
/// this Mac" promise, enforced by the OS) and may write only to its temporary folders.
public enum HelperSandbox {
    public static let sandboxExec = "/usr/bin/sandbox-exec"

    /// The profile. `writable` are folders the helper may write in (its temp and cache
    /// folders); paths are quoted, so any characters are safe.
    public static func profile(writable: [String]) -> String {
        var lines = [
            "(version 1)",
            "(allow default)",
            "(deny network*)",
            "(deny file-write*)",
            "(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\") (regex #\"^/dev/tty\"))",
        ]
        // Absolute paths only. (Compared by scalar: `hasPrefix` compares whole characters,
        // and "/" followed by a combining mark is a different character.)
        for dir in writable where dir.unicodeScalars.first == "/" {
            lines.append("(allow file-write* (subpath \(quote(dir))))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A sandbox-profile (Scheme) string literal.
    static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n", "\r", "\0": out += "?"   // never valid in our paths; keep the literal on one line
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }
}
