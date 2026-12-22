import Foundation

/// Every file location Macaw uses. Derived from the account's home directory
/// (from the password database, not `$HOME`), never from environment overrides.
public struct Paths: Equatable {
    public let home: String
    public let supportDir: String
    public let logDir: String

    public init(home: String) {
        let h = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
        self.home = h
        supportDir = h + "/Library/Application Support/macaw"
        logDir = h + "/Library/Logs/macaw"
    }

    /// The current account's paths.
    public static func current() -> Paths { Paths(home: Account.current().home) }

    public var configFile: String { supportDir + "/config.json" }
    public var lockFile: String { supportDir + "/agent.lock" }
    public var agentLog: String { logDir + "/agent.log" }
    public var applicationsDir: String { home + "/Applications" }

    /// Python environment for the fallback engine and the one-time model export
    /// (scripts/setup-engine.sh).
    public var engineDir: String { supportDir + "/engine" }
    public var enginePython: String { engineDir + "/venv/bin/python" }
    /// The exported Cohere Transcribe Nano bundle (cohere-metal's default location,
    /// so the `cohere-metal` CLI and Macaw share one copy).
    public var modelDir: String { home + "/.cache/cohere-metal/nano" }
    /// cohere-metal's 132 MB build of Nano (scripts/build-compact-model.sh), where
    /// cohere-metal's tools/build_tiny.sh writes it.
    public var compactModelDir: String { home + "/.cache/cohere-metal/nano-tiny" }
    /// Hugging Face's cache, where the original checkpoint the fallback engine reads lives.
    public var huggingFaceCache: String { home + "/.cache/huggingface" }
}

/// The logged-in account, read from the password database.
public struct Account: Equatable {
    public let user: String
    public let home: String
    public let uid: uid_t

    public init(user: String, home: String, uid: uid_t) {
        self.user = user
        self.home = home
        self.uid = uid
    }

    public static func current() -> Account {
        let uid = getuid()
        if let pw = getpwuid(uid) {
            return Account(user: String(cString: pw.pointee.pw_name),
                           home: String(cString: pw.pointee.pw_dir),
                           uid: uid)
        }
        return Account(user: NSUserName(), home: NSHomeDirectory(), uid: uid)
    }
}
