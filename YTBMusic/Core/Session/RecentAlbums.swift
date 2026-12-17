import Foundation

/// The albums played here lately, as albums: from an album's page, or from
/// the watch. Kept on the phone, most lately first.
@MainActor
final class RecentAlbums {
    static let shared = RecentAlbums()

    struct Entry: Codable, Hashable {
        var id: String
        var title: String
        var artists: [ArtistRef]
        var thumbnail: String?
    }

    private(set) var entries: [Entry]

    private let key = "recentAlbums"
    private let limit = 30

    private init() {
        entries = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    /// Puts album first.
    func note(_ album: AlbumItem) {
        let entry = Entry(id: album.id, title: album.title, artists: album.artists, thumbnail: album.thumbnail)
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
