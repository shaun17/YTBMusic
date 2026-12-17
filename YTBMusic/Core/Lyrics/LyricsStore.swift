import Foundation

/// Lyrics found before, in memory and on disk, so a song shows them again
/// offline, or after a relaunch, without asking. Online they count only if
/// found for the same title: a song known at first by little more than its
/// ID, then by its whole name, is searched again by that.
@MainActor
final class LyricsStore {
    static let shared = LyricsStore()

    private struct Saved: Codable {
        var title: String
        var lyrics: Lyrics
    }

    nonisolated static let directory: URL = OfflineStore.directory("lyrics")
    /// Files kept at most, the least lately written going first.
    nonisolated static let limit = 2000

    private var memory: [String: Lyrics] = [:]

    private init() {}

    /// The lyrics kept for track; offline, whatever title they were found by.
    func lyrics(for track: Track, offline: Bool) -> Lyrics? {
        if let found = memory[Self.key(track)] { return found }
        guard let data = try? Data(contentsOf: Self.fileURL(track.id)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              offline || saved.title == track.title
        else { return nil }
        if saved.title == track.title { memory[Self.key(track)] = saved.lyrics }
        return saved.lyrics
    }

    func keep(_ lyrics: Lyrics, for track: Track) {
        memory[Self.key(track)] = lyrics
        let saved = Saved(title: track.title, lyrics: lyrics)
        let file = Self.fileURL(track.id)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
        }
    }

    func clear() {
        memory = [:]
        OfflineStore.empty(Self.directory)
    }

    /// Down to the limit, the least lately written going first: at launch.
    nonisolated static func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        guard files.count > limit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - limit) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func key(_ track: Track) -> String { track.id + "|" + track.title }

    private nonisolated static func fileURL(_ videoID: String) -> URL {
        directory.appending(path: videoID + ".json")
    }
}
