import Foundation

/// Which transcription engine to use.
public enum EngineKind: String, Equatable, CaseIterable {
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
        public init(macOSMajor: Int, modelExported: Bool, pythonReady: Bool) {
            self.macOSMajor = macOSMajor
            self.modelExported = modelExported
            self.pythonReady = pythonReady
        }
    }

    /// Engines to try, best first, for the `engine` setting ("auto", "metal", "python").
    /// Empty means nothing can run; `problem` says why.
    public static func order(setting: String, facts: Facts) -> (engines: [EngineKind], problem: String?) {
        let metalOK = facts.macOSMajor >= 26 && facts.modelExported
        let pythonOK = facts.pythonReady
        var out: [EngineKind] = []
        switch setting {
        case "metal": if metalOK { out = [.metal] }
        case "python": if pythonOK { out = [.python] }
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
}
