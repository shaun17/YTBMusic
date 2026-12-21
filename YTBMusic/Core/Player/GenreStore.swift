import Foundation
import Observation

/// One classification per video, shared by the two audio qualities.
/// Keep corrections separate so a late response can't undo an edit.
@MainActor
@Observable
final class GenreStore {
    private struct Match: Codable {
        let genre: MusicGenre
        let date: Date
    }

    private let defaults: UserDefaults
    private var matches: [String: Match]
    private var edits: [String: MusicGenre]
    private static let matchesKey = "cache.genreMatches"
    private static let editsKey = "cache.genreEdits"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        matches = defaults.data(forKey: Self.matchesKey)
            .flatMap { try? JSONDecoder().decode([String: Match].self, from: $0) } ?? [:]
        edits = defaults.data(forKey: Self.editsKey)
            .flatMap { try? JSONDecoder().decode([String: MusicGenre].self, from: $0) } ?? [:]
    }

    func genre(for id: String, sources: [PlaySource]) -> MusicGenre {
        edits[id] ?? MusicGenre.channel(in: sources) ?? matches[id]?.genre ?? .other
    }

    func correction(for id: String) -> MusicGenre? { edits[id] }

    func set(_ genre: MusicGenre?, for id: String) {
        edits[id] = genre
        defaults.set(try? JSONEncoder().encode(edits), forKey: Self.editsKey)
    }

    func needsLookup(_ id: String, sources: [PlaySource], now: Date = .now) -> Bool {
        guard edits[id] == nil, MusicGenre.channel(in: sources) == nil else { return false }
        guard let match = matches[id] else { return true }
        return match.genre == .other && now.timeIntervalSince(match.date) > 7 * 86400
    }

    func record(_ genre: MusicGenre?, for id: String) {
        matches[id] = Match(genre: genre ?? .other, date: .now)
        defaults.set(try? JSONEncoder().encode(matches), forKey: Self.matchesKey)
    }

    func keepOnly(_ ids: Set<String>) {
        let kept = matches.filter { ids.contains($0.key) }
        if kept.count != matches.count {
            matches = kept
            defaults.set(try? JSONEncoder().encode(matches), forKey: Self.matchesKey)
        }
        let remaining = edits.filter { ids.contains($0.key) }
        if remaining.count != edits.count {
            edits = remaining
            defaults.set(try? JSONEncoder().encode(edits), forKey: Self.editsKey)
        }
    }
}
