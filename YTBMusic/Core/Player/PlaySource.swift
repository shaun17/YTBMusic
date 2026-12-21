import Foundation

/// A recorded playback source or a category inferred from a cached song's credits.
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
    /// A stable ID when available, otherwise a name.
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

    /// Credits describe the song itself. Fall back to the page it came from
    /// when credits are missing. Inferred categories never evict a saved source.
    private static func categories(for track: Track, recorded: [PlaySource]) -> [PlaySource] {
        let artists = track.artists.compactMap { artist -> PlaySource? in
            let name = artist.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let id = artist.id ?? ""
            return PlaySource(kind: .artist, ref: id.isEmpty ? name : id, title: name)
        }
        let albumName = track.album?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var result = recorded.filter { source in
            switch source.kind {
            case .artist: artists.isEmpty
            case .album: albumName.isEmpty
            case .playlist, .channel, .radio: true
            }
        }
        result += artists
        if !albumName.isEmpty {
            let id = track.album?.id ?? ""
            let ref = id.isEmpty ? "name:\(artists.first?.ref ?? ""):\(albumName)" : id
            result.append(PlaySource(kind: .album, ref: ref, title: albumName))
        }
        return result
    }

    struct Category: Sendable {
        let source: PlaySource
        var tracks: [Track] = []
        var count: Int { tracks.count }
    }

    struct Group: Identifiable, Sendable {
        let kind: Kind
        var sources: [Category]
        var id: Kind { kind }
    }

    /// Songs arrive most recently played first, also the order of each
    /// category's contents. A duet belongs to both artists, once each.
    struct Categories: Sendable {
        let groups: [Group]
        private var byID: [String: Category] = [:]
        private var unclassified: [Track] = []

        init(_ songs: [(track: Track, sources: [PlaySource])]) {
            for (track, sources) in songs {
                let labels = PlaySource.categories(for: track, recorded: sources)
                if labels.isEmpty { unclassified.append(track) }
                var seen = Set<String>()
                for label in labels where seen.insert(label.id).inserted {
                    byID[label.id, default: Category(source: label)].tracks.append(track)
                }
            }
            let byKind = Dictionary(grouping: byID.values, by: { $0.source.kind })
            groups = Kind.allCases.compactMap { kind in
                guard let items = byKind[kind] else { return nil }
                let sorted = items.sorted { a, b in
                    if a.count != b.count { return a.count > b.count }
                    return a.source.title.localizedStandardCompare(b.source.title) == .orderedAscending
                }
                return Group(kind: kind, sources: sorted)
            }
        }

        func tracks(from source: PlaySource?) -> [Track] {
            guard let source else { return unclassified }
            return byID[source.id]?.tracks ?? []
        }
    }
}
