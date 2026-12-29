import Foundation

/// YouTube Music's catalogue and streams, as the app reads them.
enum YTMusic {
    // MARK: Home

    /// The first page of the home feed, and the token for more of it.
    static func home() async throws -> (shelves: [Shelf], next: String?) {
        let resp = try await browse("FEmusic_home")
        let (tab, _) = Parse.sections(resp)
        let next = Parse.continuation(resp["contents", "singleColumnBrowseResultsRenderer", "tabs", 0, "tabRenderer", "content", "sectionListRenderer"])
        let shelves = Parse.shelves(tab, idPrefix: "home0-")
        if shelves.isEmpty { throw MusicError.empty }
        return (shelves, next)
    }

    static func homeMore(_ token: String, page: Int) async throws -> (shelves: [Shelf], next: String?) {
        let resp = try await InnerTube.call("browse", ["continuation": token])
        let (items, next) = Parse.continued(resp)
        return (Parse.shelves(items, idPrefix: "home\(page)-"), next)
    }

    // MARK: Charts

    /// The countries whose charts Home shows, as chosen in Settings.
    static var chartCountries: [String] {
        Regions.charts(UserDefaults.standard.string(forKey: Regions.chartsKey) ?? "", region: InnerTube.locale.gl)
    }

    /// The charts YouTube Music keeps for a country, whatever the region
    /// set, each a playlist: its own top lists first, then by genre where
    /// it has them.
    static func charts(in country: String) async throws -> [PlaylistItem] {
        // What else is tried shows the region's charts, not another's.
        let own = country == InnerTube.locale.gl
        let resp: JNode
        do {
            resp = try await InnerTube.call("browse", ["browseId": "FEmusic_charts", "formData": ["selectedValues": [country]]])
        } catch {
            guard own, !error.isNetworkFailure else { throw error }
            resp = try await browse("FEmusic_charts")
        }
        var charts = chartList(resp) { _ in true }
        if charts.isEmpty, own {
            // No charts of its own here: those YouTube Charts makes, as the
            // explore page shows them.
            charts = chartList(try await browse("FEmusic_explore")) { $0.hasPrefix("PL4fGSI1pDJn") }
        }
        if charts.isEmpty { throw MusicError.empty }
        return charts
    }

    // MARK: Moods and genres

    /// The moods and the genres YouTube Music plays as channels.
    static func channelGroups() async throws -> [ChannelGroup] {
        let (tab, _) = Parse.sections(try await browse("FEmusic_moods_and_genres"))
        let groups = tab.compactMap { section -> ChannelGroup? in
            let grid = section["gridRenderer"]
            let channels = grid["items"].array.compactMap { item -> Channel? in
                let b = item["musicNavigationButtonRenderer"]
                guard let params = b["clickCommand", "browseEndpoint", "params"].string else { return nil }
                // ARGB, opaque.
                let color = b["solid", "leftStripeColor"].number.map { UInt32(UInt64($0) & 0xFFFFFF) }
                return Channel(id: params, title: b["buttonText"].text, color: color)
            }
            guard !channels.isEmpty else { return nil }
            return ChannelGroup(title: grid["header", "gridHeaderRenderer", "title"].text, channels: channels)
        }
        if groups.isEmpty { throw MusicError.empty }
        return groups
    }

    /// The playlists a mood or a genre has: asked for once a session, as
    /// its tile's cover and its playing both want them.
    static func channelPlaylists(_ channel: Channel) async throws -> [PlaylistItem] {
        let key = InnerTube.locale.gl + "/" + channel.id
        if let kept = await channelMemo.playlists[key] { return HomeFilter.playlists(kept, of: channel) }
        let resp = try await browse("FEmusic_moods_and_genres_category", params: channel.id)
        let (tab, _) = Parse.sections(resp)
        var seen = Set<String>()
        let playlists = Parse.shelves(tab).flatMap(\.items).compactMap { item -> PlaylistItem? in
            guard case .playlist(let p) = item, seen.insert(p.id).inserted else { return nil }
            return p
        }
        if !playlists.isEmpty { await channelMemo.keep(playlists, for: key) }
        return HomeFilter.playlists(playlists, of: channel)
    }

    private actor ChannelMemo {
        var playlists: [String: [PlaylistItem]] = [:]
        func keep(_ p: [PlaylistItem], for key: String) { playlists[key] = p }
    }

    private static let channelMemo = ChannelMemo()

    private static func chartList(_ resp: JNode, keep: (String) -> Bool) -> [PlaylistItem] {
        let (tab, _) = Parse.sections(resp)
        var seen = Set<String>()
        return Parse.shelves(tab).flatMap(\.items).compactMap { item in
            guard case .playlist(let p) = item, keep(p.id), seen.insert(p.id).inserted else { return nil }
            return p
        }
    }

    // MARK: Search

    static func search(_ query: String, filter: SearchFilter) async throws -> SearchPage {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SearchPage(shelves: []) }
        if filter == .all {
            let resp = try await InnerTube.call("search", ["query": query])
            return parseAllSearch(resp)
        }
        // A filter may search more than one way (playlists: YouTube Music's
        // own, then the community's); their first pages go together.
        var shelves: [Shelf] = []
        var next: String?
        for (i, params) in filter.params.enumerated() {
            let resp = try await InnerTube.call("search", ["query": query, "params": params])
            let sections = resp["contents", "tabbedSearchResultsRenderer", "tabs", 0, "tabRenderer", "content", "sectionListRenderer", "contents"].array
            for c in sections {
                guard let (kind, v) = c.only, kind == "musicShelfRenderer" else { continue }
                let items = v["contents"].array.compactMap(Parse.item)
                if !items.isEmpty {
                    shelves.append(Shelf(id: "s\(i)", title: filter.label, items: items, style: .rows))
                }
                if next == nil { next = Parse.continuation(v) }
                break
            }
        }
        let merged = Shelf(id: "results", title: filter.label, items: dedupe(shelves.flatMap(\.items)), style: .rows)
        return SearchPage(shelves: merged.items.isEmpty ? [] : [merged], continuation: next)
    }

    static func searchMore(_ token: String) async throws -> (items: [MusicItem], next: String?) {
        let resp = try await InnerTube.call("search", ["continuation": token])
        let (items, next) = Parse.continued(resp)
        let parsed = items.compactMap(Parse.item)
        return (parsed, parsed.isEmpty ? nil : next)
    }

    private static func parseAllSearch(_ resp: JNode) -> SearchPage {
        let sections = resp["contents", "tabbedSearchResultsRenderer", "tabs", 0, "tabRenderer", "content", "sectionListRenderer", "contents"].array
        var page = SearchPage(shelves: [])
        // Results come one to a section, songs, videos, albums, playlists
        // and artists mixed as YouTube ranks them; people's channels and
        // podcasts are left out.
        var flat: [MusicItem] = []
        for (i, c) in sections.enumerated() {
            guard let (kind, v) = c.only else { continue }
            switch kind {
            case "musicCardShelfRenderer":
                page.top = topResult(v)
                let more = v["contents"].array.compactMap { cardTrack($0, top: page.top) }
                if !more.isEmpty {
                    page.shelves.append(Shelf(id: "top-\(i)", title: "", items: more.map(MusicItem.track), style: .rows))
                }
            case "itemSectionRenderer", "musicShelfRenderer":
                for it in v["contents"].array {
                    guard let (k, r) = it.only, k == "musicResponsiveListItemRenderer",
                          Parse.browseOf(r).page != Parse.pageChannel,
                          let item = Parse.responsiveItem(r)
                    else { continue }
                    if case .track(let t) = item, t.videoType == VideoType.podcast { continue }
                    flat.append(item)
                }
            default:
                continue
            }
        }
        let top = page.shelves.first?.items ?? []
        let rest = dedupe(top + flat).dropFirst(top.count)
        if !rest.isEmpty {
            page.shelves.append(Shelf(id: "all", title: "", items: Array(rest), style: .rows))
        }
        return page
    }

    /// A song the top result's card lists: "Song • 3:50", by whoever the
    /// card is about.
    private static func cardTrack(_ node: JNode, top: MusicItem?) -> Track? {
        guard let (kind, r) = node.only, kind == "musicResponsiveListItemRenderer" else { return nil }
        var t = Parse.responsiveTrack(r, label: true)
        guard !t.id.isEmpty, t.videoType != VideoType.podcast else { return nil }
        if t.artists.isEmpty {
            switch top {
            case .artist(let a): t.artists = [ArtistRef(id: a.id, name: a.name)]
            case .album(let al): t.artists = al.artists
            case .track(let s): t.artists = s.artists
            default: break
            }
        }
        return t
    }

    /// The card a search leads with: a song, an artist, an album or a playlist.
    private static func topResult(_ card: JNode) -> MusicItem? {
        let run = card["title", "runs", 0]
        let thumb = Parse.bestThumb(card["thumbnail"])
        let title = card["title"].text
        if let id = run["navigationEndpoint", "watchEndpoint", "videoId"].string {
            var t = Track(id: id, title: title, thumbnail: thumb, videoType: Parse.videoType(run["navigationEndpoint"]))
            Parse.fill(&t, runs: card["subtitle", "runs"].array, byline: true, label: false)
            return .track(t)
        }
        let (id, page) = Parse.browseOf(run)
        if Parse.isArtistPage(id, page) {
            let sub = Parse.groups(card["subtitle", "runs"].array).last.map { JNode(["runs": $0.map { $0.raw as Any }]).text }
            return .artist(ArtistItem(id: id, name: title, thumbnail: thumb, subtitle: sub))
        }
        if Parse.isAlbumPage(id, page) {
            var al = AlbumItem(id: id, title: title, thumbnail: thumb)
            Parse.fill(&al, runs: card["subtitle", "runs"].array)
            return .album(al)
        }
        if id.hasPrefix("VL") || page == Parse.pagePlaylist {
            return .playlist(PlaylistItem(id: id.hasPrefix("VL") ? String(id.dropFirst(2)) : id, title: title, subtitle: card["subtitle"].text, thumbnail: thumb))
        }
        return nil
    }

    /// What a search for query may be after, as it is typed.
    static func suggestions(_ query: String) async throws -> (queries: [String], items: [MusicItem]) {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return ([], []) }
        let resp = try await InnerTube.call("music/get_search_suggestions", ["input": query])
        var queries: [String] = []
        var items: [MusicItem] = []
        for sec in resp["contents"].array {
            for c in sec["searchSuggestionsSectionRenderer", "contents"].array {
                guard let (kind, v) = c.only else { continue }
                switch kind {
                case "searchSuggestionRenderer":
                    let q = v["navigationEndpoint", "searchEndpoint", "query"].string ?? v["suggestion"].text
                    if !q.isEmpty { queries.append(q) }
                case "musicResponsiveListItemRenderer":
                    if v["navigationEndpoint", "watchEndpoint"].exists {
                        let t = Parse.responsiveTrack(v, label: true)
                        if !t.id.isEmpty { items.append(.track(t)) }
                    } else if let item = Parse.responsiveItem(v) {
                        items.append(item)
                    }
                default:
                    continue
                }
            }
        }
        return (queries, items)
    }

    // MARK: Playlists, albums, artists

    static func playlist(_ id: String) async throws -> PlaylistPage {
        let id = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
        let resp = try await browse("VL" + id)
        let (tab, secondary) = Parse.sections(resp)
        guard let h = Parse.detailHeader(resp, tab: tab) else { throw MusicError.notFound }
        var p = PlaylistItem(id: id, title: h["title"].text, thumbnail: Parse.bestThumb(h["thumbnail"]))
        var subs: [String] = []
        for k in ["subtitle", "secondSubtitle"] {
            let s = h[.key(k)].text
            if !s.isEmpty { subs.append(s) }
            Parse.fill(&p, runs: h[.key(k), "runs"].array)
        }
        p.subtitle = subs.joined(separator: " · ")
        if p.author == nil {
            let strap = h["straplineTextOne"].text.trimmingCharacters(in: .whitespaces)
            if !strap.isEmpty {
                p.author = strap
            } else if let s = h["facepile", "avatarStackViewModel", "text", "content"].string {
                p.author = s
            }
        }
        let (items, next) = Parse.trackShelf(secondary + tab)
        return PlaylistPage(playlist: p, description: Parse.headerDescription(h), tracks: Parse.tracks(items), continuation: next)
    }

    static func playlistMore(_ token: String) async throws -> (tracks: [Track], next: String?) {
        let resp = try await InnerTube.call("browse", ["continuation": token])
        let (items, next) = Parse.continued(resp)
        let tracks = Parse.tracks(items)
        return (tracks, tracks.isEmpty ? nil : next)
    }

    static func album(_ id: String) async throws -> AlbumPage {
        let resp = try await browse(id)
        let (tab, secondary) = Parse.sections(resp)
        guard let h = Parse.detailHeader(resp, tab: tab) else { throw MusicError.notFound }
        var al = AlbumItem(id: id, title: h["title"].text, thumbnail: Parse.bestThumb(h["thumbnail"]))
        Parse.fill(&al, runs: h["subtitle", "runs"].array)
        let strap = h["straplineTextOne", "runs"].array
        if !strap.isEmpty {
            al.artists = strap.compactMap { r in
                let s = r["text"].str.trimmingCharacters(in: .whitespaces)
                guard !Parse.isSeparator(s) else { return nil }
                let id = Parse.browseOf(r).id
                return ArtistRef(id: id.isEmpty ? nil : id, name: s)
            }
        }
        for r in h["secondSubtitle", "runs"].array {
            if let n = Parse.trackCount(r["text"].str) { al.trackCount = n }
        }
        var (items, next) = Parse.trackShelf(secondary + tab)
        var tracks = Parse.tracks(items)
        for _ in 0..<5 {
            guard let token = next else { break }
            let more = try await playlistMore(token)
            if more.tracks.isEmpty { break }
            tracks += more.tracks
            next = more.next
        }
        // An album's songs are credited to it, and to its artists when the
        // list leaves them out.
        let ref = AlbumRef(id: id, name: al.title)
        tracks = tracks.map { t in
            var t = t
            t.album = ref
            if t.artists.isEmpty { t.artists = al.artists }
            if t.thumbnail == nil { t.thumbnail = al.thumbnail }
            return t
        }
        if (al.trackCount ?? 0) < tracks.count { al.trackCount = tracks.count }
        let playlistID = resp.find("audioPlaylistId").string
            ?? tab.first?.find("watchPlaylistEndpoint")["playlistId"].string
        items = []
        return AlbumPage(album: al, description: Parse.headerDescription(h), tracks: tracks, playlistID: playlistID)
    }

    static func artist(_ id: String) async throws -> ArtistPage {
        let resp = try await browse(id)
        guard let (_, h) = resp["header"].only else { throw MusicError.notFound }
        var artist = ArtistItem(id: id, name: h["title"].text)
        let banner = Parse.bestThumb(h["thumbnail"])
        let fg = h["foregroundThumbnail"]
        artist.thumbnail = fg.exists ? Parse.bestThumb(fg) : banner.map { Artwork.resize($0, width: 544, height: 544) }
        var description = h["description"].text
        let subscribers = h["subscriptionButton", "subscribeButtonRenderer", "subscriberCountText"].text
        let (tab, _) = Parse.sections(resp)
        for c in tab {
            if let (kind, v) = c.only, kind == "musicDescriptionShelfRenderer", description.isEmpty {
                description = v["description"].text
            }
        }
        var shelves = Parse.shelves(tab, idPrefix: "artist-")
        var top: [Track] = []
        var songsID: String?
        if let i = shelves.firstIndex(where: { $0.style == .rows && !$0.tracks.isEmpty }) {
            top = shelves[i].tracks
            if let more = shelves[i].moreBrowseID, more.hasPrefix("VL") { songsID = String(more.dropFirst(2)) }
            shelves.remove(at: i)
        }
        return ArtistPage(
            artist: artist, banner: banner,
            description: description.isEmpty ? nil : description,
            subscribers: subscribers.isEmpty ? nil : subscribers,
            topSongs: top, songsPlaylistID: songsID, shelves: shelves,
            subscribed: Auth.shared.isSignedIn ? h["subscriptionButton", "subscribeButtonRenderer", "subscribed"].raw as? Bool : nil,
            shuffle: mix(.shuffle, h["playButton", "buttonRenderer", "navigationEndpoint"]),
            radio: mix(.radio, h["startRadioButton", "buttonRenderer", "navigationEndpoint"])
        )
    }

    /// What a header's button plays: a watch endpoint, with the song it
    /// starts on, or a playlist's, without.
    private static func mix(_ kind: Mix.Kind, _ endpoint: JNode) -> Mix? {
        let e = endpoint["watchEndpoint"].exists ? endpoint["watchEndpoint"] : endpoint["watchPlaylistEndpoint"]
        guard let id = e["playlistId"].string, !id.isEmpty else { return nil }
        return Mix(kind: kind, playlistID: id, videoID: e["videoId"].string, params: e["params"].string)
    }

    // MARK: Radio

    /// Songs by their video IDs, as a queue lists them, in one request: for
    /// what the cache kept without saying what it is. A few dozen at a time.
    static func tracks(ids: [String]) async throws -> [Track] {
        let resp = try await InnerTube.call("music/get_queue", ["videoIds": ids])
        return Parse.tracks(resp["queueDatas"].array.map { $0["content"] })
    }

    /// The songs of a radio started from a track, the track first, and a
    /// token for more.
    static func radio(from videoID: String, token: String? = nil) async throws -> (tracks: [Track], next: String?) {
        try await mix(Mix(kind: .radio, playlistID: "RDAMVM" + videoID, videoID: videoID), token: token)
    }

    /// The songs of a list made as it plays, the song it starts on first,
    /// and a token for more.
    static func mix(_ mix: Mix, token: String? = nil) async throws -> (tracks: [Track], next: String?) {
        var body: [String: Any] = [
            "isAudioOnly": true,
            "enablePersistentPlaylistPanel": true,
            "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
        ]
        if let token {
            body["continuation"] = token
        } else {
            body["playlistId"] = mix.playlistID
            if let v = mix.videoID { body["videoId"] = v }
            if let p = mix.params { body["params"] = p }
        }
        let resp = try await InnerTube.call("next", body)
        var items: [JNode]
        var next: String?
        if token == nil {
            var panel = resp["contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer", "watchNextTabbedResultsRenderer",
                             "tabs", 0, "tabRenderer", "content", "musicQueueRenderer", "content", "playlistPanelRenderer"]
            if !panel.exists { panel = resp["contents"].find("playlistPanelRenderer") }
            items = panel["contents"].array
            next = Parse.continuation(panel)
        } else {
            (items, next) = Parse.continued(resp)
        }
        var tracks = Parse.tracks(items)
        if token == nil, let first = mix.videoID,
           let i = tracks.firstIndex(where: { $0.id == first || $0.videoID == first }), i > 0 {
            tracks.insert(tracks.remove(at: i), at: 0)
        }
        if tracks.isEmpty, token == nil { throw MusicError.empty }
        return (tracks, next)
    }

    // MARK: Streams

    /// Where to stream a track's audio: AAC at 128 kbps (itag 140), which
    /// the visionOS client gives anyone as a plain URL.
    static func anonymousStream(_ videoID: String) async throws -> AudioStream {
        var resp = try await InnerTube.player(videoID)
        var (status, reason) = playability(resp)
        if status == "LOGIN_REQUIRED" || takesForBot(reason) {
            // Not the song's fault, most often: the next try comes as
            // another visitor.
            await Visitor.shared.drop()
            resp = try await InnerTube.player(videoID)
            (status, reason) = playability(resp)
        }
        guard status == "OK" else {
            if takesForBot(reason) {
                await Visitor.shared.drop()
                throw MusicError.tryAgain
            }
            throw MusicError.unavailable(reason.isEmpty ? nil : reason)
        }
        let formats = resp["streamingData", "adaptiveFormats"].array
        guard let f = formats.first(where: { $0["itag"].number == 140 && $0["url"].string != nil }),
              let url = URL(string: f["url"].str)
        else { throw MusicError.unavailable("没有 AAC 音频流") }

        return audioStream(videoID, url: url, format: f, response: resp, high: false)
    }

    /// Whether a video plays, and why it doesn't.
    private static func playability(_ resp: JNode) -> (status: String, reason: String) {
        let ps = resp["playabilityStatus"]
        return (ps["status"].str, ps["reason"].string ?? ps["errorScreen", "playerErrorMessageRenderer", "reason"].text)
    }

    /// "Sign in to confirm you're not a bot", which comes as LOGIN_REQUIRED
    /// or UNPLAYABLE, as a song for adults or a private one does too.
    static func takesForBot(_ reason: String) -> Bool { reason.contains("not a bot") }

    static func accountStream(_ videoID: String, high: Bool) async throws -> (stream: AudioStream, issue: PremiumError?) {
        guard Auth.shared.isSignedIn else { throw PremiumError.signedOut }
        let sts = try await PlayerSolver.shared.signatureTimestamp()
        try Task.checkCancellation()
        let resp = try await InnerTube.call("player", [
            "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": ["signatureTimestamp": sts]],
        ])
        return try await accountStream(videoID, from: resp, high: high)
    }

    /// One signed player response can offer both qualities. A missing 141
    /// doesn't prevent this account from playing its 140.
    static func accountStream(_ videoID: String, from resp: JNode, high: Bool) async throws
        -> (stream: AudioStream, issue: PremiumError?) {
        var flags: [String: String] = [:]
        for service in resp["responseContext", "serviceTrackingParams"].array {
            for p in service["params"].array { flags[p["key"].str] = p["value"].str }
        }
        let status = resp["playabilityStatus", "status"].str
        if status == "LOGIN_REQUIRED" || flags["logged_in"] == "0" ||
            resp["responseContext", "mainAppWebResponseContext", "loggedOut"].bool {
            throw PremiumError.signedOut
        }
        guard status == "OK" else { throw MusicError.unavailable(resp["playabilityStatus", "reason"].string ?? status) }

        let formats = resp["streamingData", "adaptiveFormats"].array.filter {
            !$0["url"].str.isEmpty || !$0["signatureCipher"].str.isEmpty
        }
        let premium = high ? formats.first { $0["itag"].number == 141 } : nil
        let issue: PremiumError? = high && premium == nil ? (flags["yt_ad"] == "1" ? .noMembership : .noStream) : nil
        guard let f = premium ?? formats.first(where: { $0["itag"].number == 140 }) else {
            if let issue { throw issue }
            throw MusicError.unavailable("没有 AAC 音频流")
        }
        let url = try await PlayerSolver.shared.streamURL(f)
        guard url.scheme == "https", url.host != nil else { throw MusicError.unavailable("音频地址无效") }
        #if DEBUG
        print("[stream] web logged_in=\(flags["logged_in"] ?? "?") itag=\(Int(f["itag"].number ?? 0)) cipher=\(f["signatureCipher"].exists)")
        #endif
        return (audioStream(videoID, url: url, format: f, response: resp, high: premium != nil), issue)
    }

    private static func audioStream(_ videoID: String, url: URL, format: JNode, response: JNode, high: Bool) -> AudioStream {
        var expires = Date().addingTimeInterval(5 * 3600)
        if let e = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "expire" })?.value,
           let t = TimeInterval(e) {
            expires = Date(timeIntervalSince1970: t)
        }
        let duration = format["approxDurationMs"].number.map { $0 / 1000 } ?? response["videoDetails", "lengthSeconds"].number
        return AudioStream(
            url: url, expires: expires, gain: gain(format: format, resp: response), duration: duration,
            size: format["contentLength"].string.flatMap { Int64($0) },
            hq: high, key: AudioStream.cacheKey(videoID, hq: high)
        )
    }

    enum PremiumError: Error, Equatable {
        /// YouTube takes the account to be without Premium: it gets ads.
        case noMembership
        /// The account has Premium, or may; this song has no 256 kbps stream.
        case noStream
        /// YouTube didn't take the request as the account's.
        case signedOut
    }

    /// How many dB to change a stream by to sound as loud as YouTube's
    /// reference: its loudnessDb says how much louder it is.
    private static func gain(format: JNode, resp: JNode) -> Double {
        let ac = resp["playerConfig", "audioConfig"]
        let g: Double
        if let l = format["loudnessDb"].number {
            g = -l
        } else if let l = ac["loudnessDb"].number {
            g = -l
        } else if let abs = ac["trackAbsoluteLoudnessLkfs"].number {
            g = (ac["loudnessTargetLkfs"].number ?? -14) - abs
        } else {
            return 0
        }
        return max(-12, min(6, g))
    }

    // MARK: Lyrics

    /// YouTube Music's own lyrics of a track, untimed.
    static func lyrics(_ videoID: String) async throws -> String? {
        let resp = try await InnerTube.call("next", ["videoId": videoID])
        let tabs = resp["contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer", "watchNextTabbedResultsRenderer", "tabs"].array
        guard let browseID = tabs.lazy.map({ $0["tabRenderer", "endpoint", "browseEndpoint"] }).first(where: { be in
            be["browseEndpointContextSupportedConfigs", "browseEndpointContextMusicConfig", "pageType"].str == Parse.pageLyrics
                || be["browseId"].str.hasPrefix("MPLY")
        })?["browseId"].string else { return nil }
        let page = try await browse(browseID)
        let shelf = page["contents"].find("musicDescriptionShelfRenderer")
        let text = shelf["description"].text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: -

    private static func browse(_ id: String, params: String? = nil) async throws -> JNode {
        var body: [String: Any] = ["browseId": id]
        if let params { body["params"] = params }
        return try await InnerTube.call("browse", body)
    }

    private static func dedupe(_ items: [MusicItem]) -> [MusicItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }
}
