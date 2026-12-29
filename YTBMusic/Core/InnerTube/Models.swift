import Foundation

struct ArtistRef: Hashable, Codable, Sendable {
    /// A channel's browse ID (UC…), or nil for a credit with no page.
    var id: String?
    var name: String
}

struct AlbumRef: Hashable, Codable, Sendable {
    /// A browse ID (MPREb_…), or nil.
    var id: String?
    var name: String
}

/// YouTube Music tells songs from videos by these.
enum VideoType {
    static let song = "MUSIC_VIDEO_TYPE_ATV"
    static let official = "MUSIC_VIDEO_TYPE_OMV"
    static let userUpload = "MUSIC_VIDEO_TYPE_UGC"
    static let officialSource = "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC"
    static let podcast = "MUSIC_VIDEO_TYPE_PODCAST_EPISODE"
}

struct Track: Identifiable, Hashable, Codable, Sendable {
    /// The video ID, which streams.
    var id: String
    var title: String
    var artists: [ArtistRef] = []
    var album: AlbumRef?
    var thumbnail: String?
    /// Seconds, when known.
    var duration: TimeInterval?
    var videoType: String?
    /// As YouTube words it: "1.2B plays".
    var views: String?
    /// The music video paired with a song, when the list names one.
    var videoID: String?
    var unplayable = false

    var artistLine: String { artists.map(\.name).joined(separator: ", ") }

    var subtitle: String {
        var parts = [artistLine]
        if let name = album?.name, !name.isEmpty { parts.append(name) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var isVideo: Bool {
        guard let videoType else { return false }
        return videoType != VideoType.song && videoType != VideoType.podcast
    }

    func artwork(_ size: Int) -> URL? { Artwork.url(thumbnail, size: size) }
}

struct AlbumItem: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artists: [ArtistRef] = []
    var thumbnail: String?
    var year: Int?
    /// What YouTube Music calls it: Album, Single, EP.
    var kind: String?
    var trackCount: Int?

    var subtitle: String {
        var parts: [String] = []
        if let kind, !kind.isEmpty { parts.append(kind) }
        let names = artists.map(\.name).joined(separator: ", ")
        if !names.isEmpty { parts.append(names) }
        if let year { parts.append(String(year)) }
        return parts.joined(separator: " · ")
    }
}

struct ArtistItem: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var thumbnail: String?
    var subtitle: String?
}

struct PlaylistItem: Identifiable, Hashable, Sendable {
    /// Without the VL a browse of it takes.
    var id: String
    var title: String
    var subtitle: String?
    var thumbnail: String?
    var author: String?
    var trackCount: Int?
    /// One the signed-in listener made, which they can add songs to.
    var isMine = false
}

enum MusicItem: Identifiable, Hashable, Sendable {
    case track(Track)
    case album(AlbumItem)
    case artist(ArtistItem)
    case playlist(PlaylistItem)

    var id: String {
        switch self {
        case .track(let t): "t:" + t.id
        case .album(let a): "a:" + a.id
        case .artist(let a): "r:" + a.id
        case .playlist(let p): "p:" + p.id
        }
    }

    var title: String {
        switch self {
        case .track(let t): t.title
        case .album(let a): a.title
        case .artist(let a): a.name
        case .playlist(let p): p.title
        }
    }

    var subtitle: String {
        switch self {
        case .track(let t): t.subtitle
        case .album(let a): a.subtitle
        case .artist(let a): a.subtitle ?? ""
        case .playlist(let p): p.subtitle ?? p.author ?? ""
        }
    }

    var thumbnail: String? {
        switch self {
        case .track(let t): t.thumbnail
        case .album(let a): a.thumbnail
        case .artist(let a): a.thumbnail
        case .playlist(let p): p.thumbnail
        }
    }
}

struct Shelf: Identifiable, Hashable, Sendable {
    enum Style: Sendable { case rows, cards }
    var id: String
    var title: String
    var items: [MusicItem]
    var style: Style
    /// Where the shelf's "more" leads, a browse ID, when it leads anywhere.
    var moreBrowseID: String?

    var tracks: [Track] {
        items.compactMap { if case .track(let t) = $0 { t } else { nil } }
    }
}

/// A mood or a genre YouTube Music keeps playlists for, played as a
/// channel: a few songs of one of its playlists after another.
struct Channel: Identifiable, Hashable, Sendable {
    /// The browse params of its page.
    var id: String
    var title: String
    /// The color YouTube marks it with, as 0xRRGGBB.
    var color: UInt32?
}

/// Moods, or genres.
struct ChannelGroup: Identifiable, Hashable, Sendable {
    var title: String
    var channels: [Channel]

    var id: String { title }
}

struct PlaylistPage: Sendable {
    var playlist: PlaylistItem
    var description: String?
    var tracks: [Track]
    var continuation: String?
}

struct AlbumPage: Sendable {
    var album: AlbumItem
    var description: String?
    var tracks: [Track]
    /// The playlist the album plays as (OLAK5uy_…).
    var playlistID: String?
}

struct ArtistPage: Sendable {
    var artist: ArtistItem
    var banner: String?
    var description: String?
    var subscribers: String?
    var topSongs: [Track]
    /// The playlist of all their top songs, of which topSongs are the first few.
    var songsPlaylistID: String?
    var shelves: [Shelf]
    /// Whether the signed-in listener follows them, when YouTube says.
    var subscribed: Bool?
    /// Their songs shuffled without end, as the page's own buttons play.
    var shuffle: Mix?
    /// Their radio: their songs among others' like them, without end.
    var radio: Mix?
}

/// A list YouTube Music makes as it plays, without end, from a page's
/// button: an artist's shuffle or radio.
struct Mix: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case shuffle, radio }

    var kind: Kind
    var playlistID: String
    /// The song it starts on, when the button names one.
    var videoID: String?
    var params: String?
}

struct SearchPage: Sendable {
    var top: MusicItem?
    var shelves: [Shelf]
    var continuation: String?
}

/// Where a track's audio streams from.
struct AudioStream: Sendable {
    var url: URL
    var expires: Date
    /// How many dB to change the track by to sound as loud as YouTube's
    /// reference, already clamped.
    var gain: Double
    var duration: TimeInterval?
    /// Bytes, when YouTube says.
    var size: Int64? = nil
    /// Premium's AAC at 256 kbps, rather than anyone's at 128.
    var hq = false
    /// Only for live URLs: a failed account URL can retry anonymously.
    var fromAccount = false
    /// What it is kept on disk by: the video ID, marked for 256 kbps.
    var key = ""

    static func cacheKey(_ videoID: String, hq: Bool) -> String { hq ? videoID + "~hq" : videoID }

    /// The video ID a cache key keeps.
    static func videoID(fromKey key: String) -> String { key.hasSuffix("~hq") ? String(key.dropLast(3)) : key }
}

/// How the audio is asked for.
enum AudioQuality: String, CaseIterable, Identifiable, Sendable {
    case standard, high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: "标准 · AAC 128k"
        case .high: "高 · AAC 256k"
        }
    }
}

enum SearchFilter: String, CaseIterable, Identifiable, Sendable {
    case all, songs, videos, albums, artists, playlists

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "全部"
        case .songs: "歌曲"
        case .videos: "视频"
        case .albums: "专辑"
        case .artists: "歌手"
        case .playlists: "歌单"
        }
    }

    /// What music.youtube.com sends to filter by: playlists go through
    /// YouTube Music's own first, then the community's.
    var params: [String] {
        switch self {
        case .all: []
        case .songs: ["EgWKAQIIAWoMEA4QChADEAQQCRAF"]
        case .videos: ["EgWKAQIQAWoMEA4QChADEAQQCRAF"]
        case .albums: ["EgWKAQIYAWoMEA4QChADEAQQCRAF"]
        case .artists: ["EgWKAQIgAWoMEA4QChADEAQQCRAF"]
        case .playlists: ["EgeKAQQoADgBagwQDhAKEAMQBBAJEAU=", "EgeKAQQoAEABagwQDhAKEAMQBBAJEAU="]
        }
    }
}

enum MusicError: LocalizedError {
    case unavailable(String?)
    case notFound
    case http(Int, String?)
    case empty
    /// YouTube takes the listener for a bot, for now: not the song's fault.
    case tryAgain
    /// Not asked: the app is offline.
    case offline
    /// A Wi-Fi's sign-in page came back in place of the answer.
    case captive
    /// Offline, and the song isn't all on disk.
    case notCached

    var errorDescription: String? {
        switch self {
        case .unavailable(let reason): reason.map { "无法播放：\($0)" } ?? "这首歌暂时无法播放"
        case .notFound: "没有找到内容"
        case .http(let code, let message): message.map { "请求失败（\(code)）：\($0)" } ?? "请求失败（\(code)）"
        case .empty: "这里什么都没有"
        case .tryAgain: "YouTube 暂时不给播放，请稍后再试"
        case .offline: "现在离线，联网后再试"
        case .captive: "这个 Wi-Fi 需要先登录认证"
        case .notCached: "这首还没有缓存，联网后才能播放"
        }
    }
}

extension Error {
    /// A request given up because what wanted it went away: not worth saying.
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}
