import Foundation

/// The last few dictations, for the menu bar's "Recent" list. Kept in memory only:
/// never written to disk, gone when Macaw quits.
public struct RecentClips: Equatable {
    public struct Clip: Equatable {
        public let id: Int
        public let text: String
        public let date: Date
    }

    public var capacity: Int
    /// Seconds a clip is kept (0 = until Macaw quits).
    public var retention: TimeInterval
    public private(set) var clips: [Clip] = []   // newest first
    private var nextId = 1

    public init(capacity: Int = 5, retention: TimeInterval = 3600) {
        self.capacity = capacity
        self.retention = retention
    }

    public mutating func add(_ text: String, at date: Date) {
        guard capacity > 0 else { clips = []; return }
        clips.insert(Clip(id: nextId, text: text, date: date), at: 0)
        nextId += 1
        if clips.count > capacity { clips.removeLast(clips.count - capacity) }
    }

    /// Drop clips older than `retention`, and any beyond `capacity`.
    public mutating func prune(now: Date) {
        if retention > 0 { clips.removeAll { now.timeIntervalSince($0.date) > retention } }
        if clips.count > capacity { clips.removeLast(clips.count - max(0, capacity)) }
    }

    public mutating func clear() { clips = [] }

    public func clip(id: Int) -> Clip? { clips.first { $0.id == id } }

    /// One menu line: the start of the text on one line, cut at `maxChars`.
    public static func menuTitle(_ text: String, maxChars: Int = 60) -> String {
        let flat = text.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ")
        guard flat.count > maxChars else { return flat }
        return String(flat.prefix(maxChars - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
