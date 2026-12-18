import Foundation

/// Where songs were played from: a mood or genre's channel, a playlist or
/// chart, an album, an artist, a song's radio. Kept with a song's audio,
/// it sorts the cached songs, a kind of music each.
struct PlaySource: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case channel, playlist, album, artist, radio

        /// What the cached page heads its kind with, in this order.
        var heading: String {
            switch self {
            case .channel: "流派和心情"
            case .playlist: "歌单和排行榜"
            case .album: "专辑"
            case .artist: "歌手"
            case .radio: "单曲电台"
            }
        }

        var symbol: String {
            switch self {
            case .channel: "guitars"
            case .playlist: "music.note.list"
            case .album: "square.stack"
            case .artist: "music.mic"
            case .radio: "dot.radiowaves.left.and.right"
            }
        }
    }

    var kind: Kind
    /// The channel's, playlist's, album's or seed song's ID; the artist's name.
    var ref: String
    var title: String

    var id: String { kind.rawValue + ":" + ref }

    /// Sources a song is kept with, at most this many, the latest first.
    static let kept = 8

    /// A song's sources with one more: first, once, the oldest let go past
    /// the most kept.
    static func adding(_ source: PlaySource?, to sources: [PlaySource]) -> [PlaySource] {
        guard let source else { return sources }
        // The same source, named anew, by its latest name.
        return Array(([source] + sources.filter { $0.id != source.id }).prefix(kept))
    }

    /// A source with how many songs it gave.
    struct Count: Hashable, Sendable {
        var source: PlaySource
        var count: Int
    }

    /// A kind's sources, as the cached page lists them.
    struct Group: Identifiable, Hashable, Sendable {
        var kind: Kind
        var sources: [Count]
        var id: Kind { kind }
    }

    /// The sources of songs, each with how many it gave, by kind in the
    /// order kinds go, the most songs first.
    static func groups(_ songs: [[PlaySource]]) -> [Group] {
        var counts: [String: Count] = [:]
        for sources in songs {
            var seen = Set<String>()
            for s in sources where seen.insert(s.id).inserted {
                counts[s.id, default: Count(source: s, count: 0)].count += 1
            }
        }
        var groups: [Group] = []
        for kind in Kind.allCases {
            let found: [Count] = counts.values.filter { $0.source.kind == kind }.sorted(by: before)
            if !found.isEmpty { groups.append(Group(kind: kind, sources: found)) }
        }
        return groups
    }

    /// The most songs first, then by title.
    private static func before(_ a: Count, _ b: Count) -> Bool {
        if a.count != b.count { return a.count > b.count }
        return a.source.title.localizedStandardCompare(b.source.title) == .orderedAscending
    }
}
