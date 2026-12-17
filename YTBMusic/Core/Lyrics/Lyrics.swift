import Foundation

struct LyricLine: Identifiable, Hashable, Codable, Sendable {
    var id: Int
    /// When the line is sung, or nil for untimed lyrics.
    var time: TimeInterval?
    var text: String
}

struct Lyrics: Codable, Sendable {
    var lines: [LyricLine]
    var synced: Bool
    var source: String

    /// The line sung at time t, for synced lyrics.
    func index(at t: TimeInterval) -> Int? {
        guard synced else { return nil }
        var found: Int?
        for (i, l) in lines.enumerated() {
            guard let at = l.time else { continue }
            if at <= t + 0.25 { found = i } else { break }
        }
        return found
    }
}

/// A song's lyrics: timed ones from LRCLib where it has them, else
/// YouTube Music's own, untimed.
enum LyricsService {
    private static let api = "https://lrclib.net/api/"

    private struct Record: Decodable {
        var trackName: String?
        var artistName: String?
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
    }

    static func lyrics(for track: Track) async -> Lyrics? {
        guard !AppNetwork.isOfflineNow else { return nil }
        async let youtube = try? YTMusic.lyrics(track.id)
        let (title, artist) = query(for: track)
        if !title.isEmpty, !artist.isEmpty,
           let r = await lrclib(title: title, artist: artist, album: track.album.map { cleanTitle($0.name) },
                                seconds: track.duration, loose: track.videoType != VideoType.song) {
            if r.instrumental == true {
                return Lyrics(lines: [LyricLine(id: 0, time: nil, text: "纯音乐，请欣赏")], synced: false, source: "LRCLib")
            }
            if let synced = r.syncedLyrics, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let lines = parseLRC(synced)
                if !lines.isEmpty { return Lyrics(lines: lines, synced: true, source: "LRCLib") }
            }
            if let plain = r.plainLyrics, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return Lyrics(lines: plainLines(plain), synced: false, source: "LRCLib")
            }
        }
        if let text = await youtube {
            return Lyrics(lines: plainLines(text), synced: false, source: "YouTube Music")
        }
        return nil
    }

    // MARK: LRCLib

    private static func lrclib(title: String, artist: String, album: String?, seconds: TimeInterval?, loose: Bool) async -> Record? {
        var q = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        if let album, !album.isEmpty, album != title { q.append(URLQueryItem(name: "album_name", value: album)) }
        if let seconds { q.append(URLQueryItem(name: "duration", value: String(Int(seconds)))) }
        if let r: Record = await get("get", q), r.instrumental == true || pick(r) {
            return r
        }
        let rs: [Record] = await get("search", [
            URLQueryItem(name: "track_name", value: stripFeat(title)),
            URLQueryItem(name: "artist_name", value: artist),
        ]) ?? []
        return best(rs, seconds: seconds, loose: loose)
    }

    private static func pick(_ r: Record) -> Bool {
        !(r.syncedLyrics ?? "").isEmpty || !(r.plainLyrics ?? "").isEmpty
    }

    /// Of what a search found, the lyrics of the song this long: within 3
    /// seconds, timed ones first; when loose (a video, whose length may
    /// differ from the song's), the closest within 20.
    private static func best(_ rs: [Record], seconds: TimeInterval?, loose: Bool) -> Record? {
        var best: Record?
        var bestScore = Double.infinity
        for r in rs where pick(r) || r.instrumental == true {
            var diff = 0.0
            if let seconds, let d = r.duration {
                diff = abs(d - seconds)
                if diff > 3, !(loose && diff <= 20) { continue }
            }
            let score = diff + ((r.syncedLyrics ?? "").isEmpty ? 10 : 0)
            if score < bestScore {
                best = r
                bestScore = score
            }
        }
        return best
    }

    private static func get<T: Decodable>(_ path: String, _ query: [URLQueryItem]) async -> T? {
        var comps = URLComponents(string: api + path)!
        comps.queryItems = query
        var req = URLRequest(url: comps.url!)
        req.setValue("YTBMusic-iOS (personal client)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 12
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Parsing

    static func parseLRC(_ lrc: String) -> [LyricLine] {
        var out: [(TimeInterval, String)] = []
        for raw in lrc.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            let stamps = line.matches(of: #/\[(\d+):(\d+)(?:[.:](\d+))?\]/#)
            guard let last = stamps.last else { continue }
            let text = line[last.range.upperBound...].trimmingCharacters(in: .whitespaces)
            for m in stamps {
                var t = (Double(m.1) ?? 0) * 60 + (Double(m.2) ?? 0)
                if let frac = m.3 { t += (Double(frac) ?? 0) / pow(10, Double(frac.count)) }
                out.append((t, text))
            }
        }
        out.sort { $0.0 < $1.0 }
        // Blank lines are kept as breaths between verses, but not at the start.
        while let first = out.first, first.1.isEmpty { out.removeFirst() }
        return out.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    static func plainLines(_ text: String) -> [LyricLine] {
        text.components(separatedBy: "\n").enumerated().map {
            LyricLine(id: $0.offset, time: nil, text: $0.element.trimmingCharacters(in: .whitespaces))
        }
    }

    // MARK: Names

    /// The song a track is, as LRCLib names it: a video's
    /// "Artist - Title (Official Video)" read as its artist and title.
    static func query(for t: Track) -> (title: String, artist: String) {
        var artist = t.artists.first.map { cleanArtist($0.name) } ?? ""
        var title = cleanTitle(t.title)
        if t.videoType != VideoType.song, let split = splitVideoTitle(title) {
            artist = cleanArtist(split.artist)
            title = stripFeat(split.title)
        }
        return (title, artist)
    }

    /// Drops what a video's title adds to the song's name: "(Official
    /// Video)", "[MV]", "(Lyrics)" and the like.
    static func cleanTitle(_ s: String) -> String {
        var s = s
        let junk = #/(?i)\b(official|video|audio|lyrics?|mv|m/v|visuali[sz]er|hd|hq|4k|remaster(ed)?|explicit|color coded|eng sub|letra|music video|performance)\b|官方|歌词|歌詞|字幕|高清|完整版/#
        for m in s.matches(of: #/\s*[(\[【（「]([^)\]】）」]*)[)\]】）」]/#).reversed() where m.1.contains(junk) {
            s.removeSubrange(m.range)
        }
        return s.replacing(#/\s{2,}/#, with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func stripFeat(_ s: String) -> String {
        s.replacing(#/(?i)\s*([(\[]\s*(feat\.?|ft\.?|featuring|with)\s[^)\]]*[)\]]|\s(feat\.?|ft\.?|featuring)\s.*$)/#, with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    static func splitVideoTitle(_ s: String) -> (artist: String, title: String)? {
        guard let m = s.firstMatch(of: #/\s+[-–—|]\s+/#) else { return nil }
        let artist = s[..<m.range.lowerBound].trimmingCharacters(in: .whitespaces)
        let title = s[m.range.upperBound...].trimmingCharacters(in: .whitespaces)
        return artist.isEmpty || title.isEmpty ? nil : (artist, title)
    }

    /// Drops what a channel's name adds to the artist's: " - Topic", "VEVO".
    static func cleanArtist(_ s: String) -> String {
        var s = s.trimmingCharacters(in: .whitespaces)
        for suffix in [" - Topic", "VEVO", " Official", " official"] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return s
    }
}
