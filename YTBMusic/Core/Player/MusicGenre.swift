import Foundation

enum MusicGenre: String, CaseIterable, Codable, Sendable {
    case pop, rock, folk, soul, hipHop, electronic, jazz, classical, instrumental, other

    var title: String {
        switch self {
        case .pop: "流行"
        case .rock: "摇滚"
        case .folk: "民谣"
        case .soul: "R&B 与灵魂乐"
        case .hipHop: "嘻哈"
        case .electronic: "电子"
        case .jazz: "爵士与蓝调"
        case .classical: "古典"
        case .instrumental: "轻音乐与原声"
        case .other: "其他"
        }
    }

    /// Only explicit genre tags count. A mood, chart or country alone
    /// doesn't identify a song's style.
    init?(tag: String) {
        switch tag.lowercased().filter({ $0.isLetter || $0.isNumber }) {
        case "pop", "jpop", "kpop", "cpop", "mandopop", "cantopop", "poplatino", "indiepop",
             "流行", "流行乐", "流行音乐", "华语流行", "華語流行", "华语流行音乐", "日本流行音乐", "韩国流行音乐",
             "国语流行", "粤语流行", "欧美流行", "华语流行乐", "日本流行乐", "韩国流行乐": self = .pop
        case "rock", "alternativerock", "indierock", "hardrock", "metal", "heavymetal", "punk", "punkrock",
             "rockroll", "rockmetal", "摇滚", "摇滚乐", "摇滚音乐", "另類搖滾", "搖滾", "金属", "朋克": self = .rock
        case "folk", "indiefolk", "folkrock", "contemporaryfolk", "民谣", "民謠", "民谣音乐": self = .folk
        case "rb", "rbsoul", "rbandsoul", "soul", "neosoul", "contemporaryrb", "节奏布鲁斯", "灵魂乐",
             "节奏蓝调", "节奏布鲁斯和灵魂乐": self = .soul
        case "hiphop", "hiphoprap", "rap", "trap", "嘻哈", "嘻哈音乐", "说唱", "饒舌": self = .hipHop
        case "dance", "electronic", "electronica", "danceelectronic", "edm", "house", "techno", "trance",
             "电子", "电子音乐", "电子舞曲", "舞曲", "舞曲和电子音乐", "舞曲和电子乐": self = .electronic
        case "jazz", "smoothjazz", "blues", "爵士", "爵士乐", "爵士音乐", "蓝调", "布鲁斯": self = .jazz
        case "classical", "classicalcrossover", "orchestral", "opera", "古典", "古典音乐", "古典樂": self = .classical
        case "easylistening", "instrumental", "newage", "ambient", "soundtrack", "originalscore", "filmscore",
             "轻音乐", "环境音乐", "纯音乐", "原声音乐", "影视原声": self = .instrumental
        default: return nil
        }
    }

    static func channel(in sources: [PlaySource]) -> MusicGenre? {
        for source in sources where source.kind == .channel {
            if let genre = MusicGenre(tag: source.title) { return genre }
        }
        return nil
    }
}

enum GenreLookup {
    struct Song: Decodable, Sendable {
        let trackName: String
        let artistName: String
        let primaryGenreName: String?
        let trackTimeMillis: Double?
    }

    private struct Response: Decodable {
        let results: [Song]
    }

    private static func title(_ raw: String) -> String {
        let name = LyricsService.cleanTitle(raw)
            .replacing(#/\s*[(（]合作音[乐樂]人[：:][^）)]*[）)]/#, with: "")
        return LyricsService.stripFeat(name)
    }

    private static func key(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Reject unrelated recordings, then prefer the closest runtime.
    /// Videos often have spoken intros or credits, so their duration is only a hint.
    static func match(_ results: [Song], for track: Track) -> MusicGenre? {
        let query = LyricsService.query(for: track)
        let name = key(title(query.title))
        let artist = key(query.artist)
        guard !name.isEmpty, !artist.isEmpty else { return nil }
        var best: (genre: MusicGenre, distance: Double)?
        for song in results {
            guard let tag = song.primaryGenreName, let genre = MusicGenre(tag: tag),
                  key(title(song.trackName)) == name else { continue }
            let names = song.artistName.components(separatedBy: CharacterSet(charactersIn: ",&、"))
            guard key(song.artistName) == artist || names.contains(where: { key($0) == artist }) else { continue }
            var distance = Double.infinity
            if let seconds = track.duration, seconds > 0, let ms = song.trackTimeMillis {
                distance = abs(ms / 1000 - seconds)
                if !track.isVideo && distance > 12 { continue }
            }
            if let best, best.distance <= distance { continue }
            best = (genre, distance)
        }
        return best?.genre
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config)
    }()

    static func fetch(_ track: Track, country: String) async throws -> MusicGenre? {
        let query = LyricsService.query(for: track)
        let name = title(query.title)
        guard !name.isEmpty, !query.artist.isEmpty else { return nil }
        var url = URLComponents(string: "https://itunes.apple.com/search")!
        url.queryItems = [
            URLQueryItem(name: "term", value: query.artist + " " + name),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "lang", value: "en_us"),
            URLQueryItem(name: "limit", value: "12")
        ]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let endpoint = url.url else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: endpoint)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return match(try JSONDecoder().decode(Response.self, from: data).results, for: track)
    }
}
