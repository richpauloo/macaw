import Foundation

enum FileSafetyError: Error, CustomStringConvertible {
    case notADirectory(String)
    case wrongOwner(String)
    case createFailed(String, Int32)

    var description: String {
        switch self {
        case .notADirectory(let p): return "\(p) is not a directory (or is a symlink)"
        case .wrongOwner(let p): return "\(p) is not owned by you"
        case .createFailed(let p, let e): return "could not create \(p): \(String(cString: strerror(e)))"
        }
    }
}

enum FileSafety {
    /// Make sure `path` is a real directory (not a symlink) owned by us with mode 0700.
    static func ensurePrivateDirectory(_ path: String) throws {
        var st = stat()
        if lstat(path, &st) != 0 {
            let parent = (path as NSString).deletingLastPathComponent
            if !FileManager.default.fileExists(atPath: parent) {
                try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            }
            if mkdir(path, 0o700) != 0 && errno != EEXIST {
                throw FileSafetyError.createFailed(path, errno)
            }
            guard lstat(path, &st) == 0 else { throw FileSafetyError.createFailed(path, errno) }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { throw FileSafetyError.notADirectory(path) }
        guard st.st_uid == getuid() else { throw FileSafetyError.wrongOwner(path) }
        if st.st_mode & 0o077 != 0 { chmod(path, 0o700) }
    }

    /// The per-user temporary directory (not `$TMPDIR`, which a parent process could set).
    static func userTempDir() -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        if n > 0 && n <= buf.count { return String(cString: buf) }
        return NSTemporaryDirectory()
    }

    /// Resolve symlinks; nil if the path does not exist.
    static func realPath(_ path: String) -> String? {
        guard let r = Darwin.realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    /// Path of the running executable (resolved).
    static func selfExecutablePath() -> String {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buf = [CChar](repeating: 0, count: Int(size) + 1)
        if _NSGetExecutablePath(&buf, &size) == 0, let real = realPath(String(cString: buf)) {
            return real
        }
        return Bundle.main.executablePath ?? CommandLine.arguments[0]
    }
}

extension FileSafety {
    /// Why `path` could be changed by someone other than you (or the system), or nil if
    /// it can't: it must be owned by you or root and not writable by group or others.
    /// Symlinks are checked as themselves; the caller checks what they point to.
    static func notPrivatelyWritable(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return "\(path) is missing" }
        if st.st_uid != getuid() && st.st_uid != 0 { return "\(path) belongs to another user" }
        if (st.st_mode & S_IFMT) != S_IFLNK && st.st_mode & 0o022 != 0 {
            return "\(path) can be changed by other users (chmod go-w)"
        }
        return nil
    }
}

extension FileSafety {
    /// Replace `path` with `data` in one step, readable by you only: written to a new
    /// file beside it, then renamed over it (a reader never sees half a file, and a
    /// symlink at `path` is replaced, not followed).
    static func writePrivateFile(_ path: String, _ data: Data) throws {
        let dir = (path as NSString).deletingLastPathComponent
        let tmp = "\(dir)/.\((path as NSString).lastPathComponent).\(getpid()).tmp"
        unlink(tmp)
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FileSafetyError.createFailed(tmp, errno) }
        let ok = data.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { return false }
                off += n
            }
            return fsync(fd) == 0
        }
        let err = errno
        close(fd)
        guard ok, rename(tmp, path) == 0 else {
            let e = ok ? errno : err
            unlink(tmp)
            throw FileSafetyError.createFailed(path, e)
        }
    }
}
