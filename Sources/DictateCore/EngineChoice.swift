import Foundation

/// Which transcription engine to use.
public enum EngineKind: String, Equatable, CaseIterable {
    /// cohere-metal with cohere-metal's 132 MB build of Nano (scripts/build-compact-model.sh).
    /// Opt in with the `model` setting; macOS 26+.
    case compact
    /// cohere-metal: hand-written Metal kernels; macOS 26+.
    case metal
    /// The same model through PyTorch on the GPU (MPS), in a helper process. Any macOS
    /// with the Python environment from scripts/setup-engine.sh.
    case python
}

public enum EngineChoice {
    public struct Facts: Equatable {
        public var macOSMajor: Int
        public var modelExported: Bool
        public var pythonReady: Bool
        /// The 132 MB model is built (scripts/build-compact-model.sh).
        public var compactBuilt: Bool
        public init(macOSMajor: Int, modelExported: Bool, pythonReady: Bool, compactBuilt: Bool = false) {
            self.macOSMajor = macOSMajor
            self.modelExported = modelExported
            self.pythonReady = pythonReady
            self.compactBuilt = compactBuilt
        }
    }

    /// Engines to try, best first, for the `engine` setting ("auto", "metal", "python")
    /// and the `model` setting ("standard", "compact"). Empty means nothing can run;
    /// `problem` says why.
    ///
    /// The compact model only ever goes in front: if it can't run, or fails its self-test,
    /// the rest of the list is exactly what the standard model would have used.
    public static func order(setting: String, model: String = "standard", facts: Facts) -> (engines: [EngineKind], problem: String?) {
        let metalOK = facts.macOSMajor >= 26 && facts.modelExported
        let pythonOK = facts.pythonReady
        var out: [EngineKind] = []
        if usesCompact(setting: setting, model: model, facts: facts) { out.append(.compact) }
        switch setting {
        case "metal": if metalOK { out.append(.metal) }
        case "python": if pythonOK { out.append(.python) }
        default:
            if metalOK { out.append(.metal) }
            if pythonOK { out.append(.python) }
        }
        guard out.isEmpty else { return (out, nil) }
        if !facts.pythonReady && !facts.modelExported {
            return ([], "The speech model isn't installed. Run scripts/setup-engine.sh.")
        }
        if setting == "metal" {
            return ([], facts.macOSMajor < 26 ? "The Metal engine needs macOS 26 or later."
                                               : "The speech model isn't exported. Run scripts/setup-engine.sh.")
        }
        return ([], "The Python engine isn't set up. Run scripts/setup-engine.sh.")
    }

    static func usesCompact(setting: String, model: String, facts: Facts) -> Bool {
        model == "compact" && setting != "python" && facts.macOSMajor >= 26 && facts.compactBuilt
    }

    /// Why the 132 MB model you asked for won't be used, or nil (asked for and usable, or
    /// not asked for). Standard Nano is used instead.
    public static func modelNote(setting: String, model: String, facts: Facts) -> String? {
        guard model == "compact", !usesCompact(setting: setting, model: model, facts: facts) else { return nil }
        if setting == "python" { return "The 132 MB model runs only on the Metal engine; the Python engine uses standard Nano." }
        if facts.macOSMajor < 26 { return "The 132 MB model needs macOS 26 or later; using standard Nano." }
        return "The 132 MB model isn't built (run scripts/build-compact-model.sh); using standard Nano."
    }
}
