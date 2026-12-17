import Foundation

extension AudioCache {
    /// The limits Settings offers, in MB, and the one kept unless another is chosen.
    static let limitChoices = [500, 1024, 2048, 5120]
    static let defaultLimitMB = 2048
    static let limitKey = "audioCacheLimitMB"

    /// A song's audio on disk, as the trimming weighs it.
    struct CachedFile: Sendable, Equatable {
        var key: String
        var bytes: Int64
        var modified: Date
        var complete: Bool
        var pinned: Bool
    }

    /// What goes, by key, to bring the cache within limit: first what was
    /// left half fetched over ten minutes ago, then whole songs, the least
    /// lately played first. Kept whatever: the pinned, and the protected
    /// (playing, or being fetched).
    static func evictions(_ files: [CachedFile], limit: Int64, protected: Set<String>, now: Date) -> [String] {
        var total = files.reduce(0) { $0 + $1.bytes }
        guard total > limit else { return [] }
        let free = files.filter { !$0.pinned && !protected.contains($0.key) }
        let stale = free.filter { !$0.complete && now.timeIntervalSince($0.modified) > 600 }.sorted { $0.modified < $1.modified }
        let whole = free.filter(\.complete).sorted { $0.modified < $1.modified }
        var gone: [String] = []
        for f in stale + whole where total > limit {
            gone.append(f.key)
            total -= f.bytes
        }
        return gone
    }
}
