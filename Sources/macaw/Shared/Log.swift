import Foundation

/// Append-only log file (mode 0600, rotated at 512 KB).
///
/// Privacy rule for every call site: log states, lengths and reasons, never dictated
/// text and never keystrokes.
final class Log {
    static let shared = Log()

    private let queue = DispatchQueue(label: "macaw.log")
    private var fd: Int32 = -1
    private var path: String?
    private var mirror = false
    private let maxBytes: off_t = 512 * 1024
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// Open (or create) the log. `mirrorToStderr` also prints, for interactive commands.
    func open(path: String, mirrorToStderr: Bool) {
        queue.sync {
            self.path = path
            self.mirror = mirrorToStderr
            self.reopen()
        }
    }

    func setMirror(_ on: Bool) { queue.sync { mirror = on } }

    private func reopen() {
        if fd >= 0 { close(fd); fd = -1 }
        guard let path else { return }
        fd = Darwin.open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 { fchmod(fd, 0o600) }
    }

    private func rotateIfNeeded() {
        guard fd >= 0, let path else { return }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > maxBytes else { return }
        close(fd)
        fd = -1
        _ = rename(path, path + ".1")
        reopen()
    }

    func write(_ level: String, _ message: String) {
        let line = "\(formatter.string(from: Date())) [\(level)] \(message)\n"
        queue.async {
            if self.mirror { FileHandle.standardError.write(Data(line.utf8)) }
            guard self.fd >= 0 else { return }
            self.rotateIfNeeded()
            line.utf8CString.withUnsafeBufferPointer { buf in
                _ = Darwin.write(self.fd, buf.baseAddress, buf.count - 1)
            }
        }
    }

    /// Wait until queued lines are written (before exiting).
    func flush() { queue.sync {} }
}

func logInfo(_ s: String) { Log.shared.write("info", s) }
func logWarn(_ s: String) { Log.shared.write("warn", s) }
func logError(_ s: String) { Log.shared.write("error", s) }
func logDebug(_ s: String) { Log.shared.write("debug", s) }
