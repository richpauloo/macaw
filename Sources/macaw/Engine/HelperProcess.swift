import Darwin
import Foundation
import DictateCore

/// Starts and owns the Python helper process, isolated from Macaw:
///
/// - **Its own privacy identity.** Macaw holds Microphone, Accessibility and Input
///   Monitoring. A child process normally shares those grants (macOS holds the parent
///   "responsible" for it), so code in the helper's Python environment could use them.
///   The helper is started with responsibility disclaimed: macOS treats it as its own
///   program, with none of Macaw's permissions. It doesn't need any: Macaw records the
///   audio and sends it over a pipe.
/// - **No network, few writes.** It runs under `sandbox-exec` with `HelperSandbox`'s
///   profile.
/// - **Nothing inherited** but stdin, stdout and stderr (POSIX_SPAWN_CLOEXEC_DEFAULT).
///
/// Both protections use interfaces Apple doesn't document for apps (the ones Chromium
/// and terminal apps use). If a future macOS removes one, the helper still starts,
/// without it, and `isolation` says so (shown by `macaw doctor` and `macaw selftest`).
final class HelperProcess {
    struct Isolation: Equatable, CustomStringConvertible {
        var ownPrivacyIdentity: Bool
        var sandboxed: Bool
        var description: String {
            [ownPrivacyIdentity ? "own privacy identity" : "SHARES MACAW'S PERMISSIONS",
             sandboxed ? "sandboxed, no network" : "NOT SANDBOXED"].joined(separator: ", ")
        }
    }

    let pid: pid_t
    let stdin: FileHandle
    let stdout: FileHandle
    let isolation: Isolation
    /// Called once, on the main queue, when the process exits (status as from waitpid).
    var onExit: ((Int32) -> Void)? {
        get { state.lock.lock(); defer { state.lock.unlock() }; return state.onExit }
        set { state.lock.lock(); state.onExit = newValue; state.lock.unlock() }
    }

    /// Shared with the reaper thread, which outlives this object if it must.
    private final class ExitState {
        let lock = NSLock()
        var exited = false
        var onExit: ((Int32) -> Void)?
    }
    private let state = ExitState()

    var isRunning: Bool { state.lock.lock(); defer { state.lock.unlock() }; return !state.exited }

    /// - Parameters:
    ///   - sandbox: run under `HelperSandbox` (if this macOS has `sandbox-exec`).
    ///   - stderrPath: the helper's stderr goes here (created 0600, truncated).
    init(executable: String, arguments: [String], environment: [String: String],
         currentDirectory: String, stderrPath: String, sandbox: Bool) throws {
        var argv = [executable] + arguments
        var path = executable
        var sandboxed = false
        if sandbox, FileManager.default.isExecutableFile(atPath: HelperSandbox.sandboxExec) {
            let writable = [FileSafety.userTempDir(), HelperProcess.userCacheDir()]
                .compactMap { FileSafety.realPath($0) }
            argv = [HelperSandbox.sandboxExec, "-p", HelperSandbox.profile(writable: writable)] + argv
            path = HelperSandbox.sandboxExec
            sandboxed = true
        }

        var inPipe: [Int32] = [-1, -1], outPipe: [Int32] = [-1, -1]
        guard pipe(&inPipe) == 0 else { throw EngineError.helperFailed("pipe: \(String(cString: strerror(errno)))") }
        guard pipe(&outPipe) == 0 else {
            close(inPipe[0]); close(inPipe[1])
            throw EngineError.helperFailed("pipe: \(String(cString: strerror(errno)))")
        }
        let errFD = Darwin.open(stderrPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        defer {
            close(inPipe[0]); close(outPipe[1])
            if errFD >= 0 { close(errFD) }
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        if errFD >= 0 {
            posix_spawn_file_actions_adddup2(&actions, errFD, 2)
        } else {
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addchdir_np(&actions, currentDirectory)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Only the three descriptors above survive into the helper.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setsigdefault(&attr, &all)   // Macaw ignores SIGPIPE etc.; the helper shouldn't
        let disclaimed = HelperProcess.disclaimResponsibility(&attr)

        let envp = environment.map { "\($0.key)=\($0.value)" }
        var newPid: pid_t = 0
        let rc = withCStrings(argv) { cargv in
            withCStrings(envp) { cenv in
                posix_spawn(&newPid, path, &actions, &attr, cargv, cenv)
            }
        }
        guard rc == 0 else {
            close(inPipe[1]); close(outPipe[0])
            throw EngineError.helperFailed("could not start \(executable): \(String(cString: strerror(rc)))")
        }
        _ = fcntl(inPipe[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(outPipe[0], F_SETFD, FD_CLOEXEC)
        // Writing to a helper that died must fail with EPIPE, not kill Macaw.
        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
        pid = newPid
        stdin = FileHandle(fileDescriptor: inPipe[1], closeOnDealloc: true)
        stdout = FileHandle(fileDescriptor: outPipe[0], closeOnDealloc: true)
        isolation = Isolation(ownPrivacyIdentity: disclaimed, sandboxed: sandboxed)

        // One thread waits for the exit and reaps it: no zombie, and no signal is ever
        // sent to a pid that was reaped (and could belong to another process by then).
        let state = self.state
        let reaper = Thread {
            var status: Int32 = 0
            while waitpid(newPid, &status, 0) == -1 && errno == EINTR {}
            state.lock.lock()
            state.exited = true
            let handler = state.onExit
            state.onExit = nil
            state.lock.unlock()
            if let handler { DispatchQueue.main.async { handler(status) } }
        }
        reaper.name = "macaw.helper-reaper"
        reaper.start()
    }

    deinit {
        terminate()
    }

    /// Stop the helper: close its stdin (it exits on EOF), SIGTERM, and SIGKILL if it's
    /// still there 2 s later.
    func terminate() {
        try? stdin.close()
        send(SIGTERM)
        let state = self.state, pid = self.pid
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            state.lock.lock()
            if !state.exited { kill(pid, SIGKILL) }
            state.lock.unlock()
        }
    }

    /// Kill it now (a wedged helper).
    func kill9() { send(SIGKILL) }

    private func send(_ sig: Int32) {
        state.lock.lock()
        if !state.exited { kill(pid, sig) }
        state.lock.unlock()
    }

    // MARK: Private interfaces

    private typealias SetDisclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    private typealias ResponsibleFor = @convention(c) (pid_t) -> pid_t
    private typealias SandboxCheck = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32

    private static func symbol<T>(_ name: String, as: T.Type) -> T? {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }   // RTLD_DEFAULT
        return unsafeBitCast(p, to: T.self)
    }

    private static func disclaimResponsibility(_ attr: inout posix_spawnattr_t?) -> Bool {
        guard let f = symbol("responsibility_spawnattrs_setdisclaim", as: SetDisclaim.self) else { return false }
        return f(&attr, 1) == 0
    }

    /// Check a running process from the outside: whom macOS holds responsible for it
    /// (its own pid when disclaimed), and whether it's sandboxed. nil when unknown.
    static func inspect(pid: pid_t) -> (responsible: pid_t?, sandboxed: Bool?) {
        let responsible = symbol("responsibility_get_pid_responsible_for_pid", as: ResponsibleFor.self).map { $0(pid) }
        let sandboxed = symbol("sandbox_check", as: SandboxCheck.self).map { $0(pid, nil, 0) == 1 }
        return (responsible, sandboxed)
    }

    /// The per-user cache folder (Metal shader caches and the like).
    static func userCacheDir() -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count)
        return n > 0 && n <= buf.count ? String(cString: buf) : NSTemporaryDirectory()
    }
}

/// Run `body` with `strings` as a NULL-terminated C array.
private func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
    var cs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    cs.append(nil)
    defer { for p in cs { free(p) } }
    return body(cs)
}
