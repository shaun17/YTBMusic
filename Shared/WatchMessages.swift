import Foundation

// What the watch and the phone say to each other: JSON, through
// WatchConnectivity's message data. The watch asks; the phone answers
// with albums to choose from, or plays one.

/// What the watch asks the phone.
enum WatchRequest: Codable, Sendable {
    /// The albums of a shelf.
    case shelf(WatchShelf.Kind)
    /// Play an album from its first song.
    case play(albumID: String)
}

/// Albums the watch lists under one heading.
struct WatchShelf: Codable, Sendable, Hashable {
    /// In the order the watch lists them.
    enum Kind: String, Codable, Sendable, CaseIterable {
        /// Albums played on the phone lately, most lately first.
        case recent
        /// Albums by the artist of the song playing.
        case artist
        /// Albums saved to the listener's YouTube Music library.
        case saved
    }

    var kind: Kind
    var title: String
    var albums: [WatchAlbum]
    /// Why it has no albums, when it has none.
    var note: String?
}

struct WatchAlbum: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var title: String
    /// Its artists, or what it is and when, under the title.
    var subtitle: String
    /// A small cover, to load straight from the CDN.
    var artwork: URL?
}

/// The phone's answer: a shelf, or what went wrong.
struct WatchReply: Codable, Sendable {
    var shelf: WatchShelf?
    var error: String?
}

/// Albums a shelf sends at most, to keep a message well inside
/// WatchConnectivity's size limit.
let watchShelfLimit = 50
