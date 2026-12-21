import Foundation

extension AudioCache {
    /// What is kept beside a song's audio, as `<key>.json`: how far it
    /// came, and what it is. Fields added later are optional, so what was
    /// kept before still reads.
    struct Meta: Codable, Sendable, Equatable {
        var size: Int64
        var gain: Double
        var duration: TimeInterval?
        var chunks: [Bool]
        /// The song, to list it offline: none in what was kept before.
        var track: Track?
        /// Kept out of the trimming, for "keep offline": none yet.
        var pinned: Bool?
        /// Where it was played from, the latest first: none before.
        var sources: [PlaySource]?

        var isComplete: Bool { !chunks.isEmpty && !chunks.contains(false) }
    }
}
