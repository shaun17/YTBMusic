import Foundation

/// Reading what YouTube Music lists from the renderers its pages show them
/// in. Words differ by language, so what a run is goes by where it leads
/// (a browse ID, a page type) and its shape (3:45, 2017, 1.2B plays)
/// rather than by what it says.
enum Parse {
    static let greyOut = "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT"
    static let pageAlbum = "MUSIC_PAGE_TYPE_ALBUM"
    static let pageArtist = "MUSIC_PAGE_TYPE_ARTIST"
    static let pageChannel = "MUSIC_PAGE_TYPE_USER_CHANNEL"
    static let pagePlaylist = "MUSIC_PAGE_TYPE_PLAYLIST"
    static let pagePodcast = "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE"
    static let pageLyrics = "MUSIC_PAGE_TYPE_TRACK_LYRICS"

    // MARK: Shapes of words

    /// "3:45" or "1:02:03" as seconds.
    static func duration(_ s: String) -> TimeInterval? {
        let s = s.trimmingCharacters(in: .whitespaces)
        guard s.wholeMatch(of: #/\d{1,3}(:\d{2}){1,2}/#) != nil else { return nil }
        return TimeInterval(s.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) })
    }

    static func year(_ s: String) -> Int? {
        guard let m = s.trimmingCharacters(in: .whitespaces).wholeMatch(of: #/(\d{4})\s?[年년]?/#) else { return nil }
        return Int(m.1)
    }

    /// Whether s counts plays or views, as "1.2B plays" or "12亿次观看": a
    /// number, then words in lowercase or CJK (so "50 Cent" stays an artist).
    static func looksLikeCount(_ s: String) -> Bool {
        if s.wholeMatch(of: #/[^\d:：]{1,16}[:：]\s*\d.*/#) != nil { return true }
        guard let m = s.prefixMatch(of: #/\d[\d.,]*\s?[KMBkmb万萬亿億]?/#) else { return false }
        let rest = s[m.range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let c = rest.unicodeScalars.first else { return false }
        if CharacterSet.lowercaseLetters.contains(c) { return true }
        switch c.value {
        case 0x3040...0x30FF, 0x3400...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF: return true
        default: return false
        }
    }

    /// "100 songs" as 100, or nil if s doesn't count songs.
    static func trackCount(_ s: String) -> Int? {
        let s = s.trimmingCharacters(in: .whitespaces)
        guard let m = s.prefixMatch(of: #/(?i)(\d[\d,.\s]*)\s*(songs?|tracks?|videos?|episodes?|首|曲|个视频|個影片|本の動画)/#) else { return nil }
        return Int(String(m.1).filter(\.isNumber))
    }

    static func isSeparator(_ s: String) -> Bool {
        switch s.trimmingCharacters(in: .whitespaces) {
        case "", "•", "·", "&", ",", "、", "and", "和", "與", "y", "e", "et", "und", "と": true
        default: false
        }
    }

    // MARK: Runs

    /// The largest of the thumbnails under v.
    static func bestThumb(_ v: JNode) -> String? {
        var best: String?
        var size = -1.0
        for t in v.find("thumbnails").array {
            let area = (t["width"].number ?? 0) * (t["height"].number ?? 0)
            if let u = t["url"].string, !u.isEmpty, area >= size {
                best = u
                size = area
            }
        }
        if let b = best, b.hasPrefix("//") { return "https:" + b }
        return best
    }

    /// Where a run leads: a browse ID and the kind of its page.
    static func browseOf(_ r: JNode) -> (id: String, page: String) {
        let be = r["navigationEndpoint", "browseEndpoint"]
        return (be["browseId"].str, be["browseEndpointContextSupportedConfigs", "browseEndpointContextMusicConfig", "pageType"].str)
    }

    static func isArtistPage(_ id: String, _ page: String) -> Bool {
        page == pageArtist || page == pageChannel || (page.isEmpty && id.hasPrefix("UC"))
    }

    static func isAlbumPage(_ id: String, _ page: String) -> Bool {
        page == pageAlbum || id.hasPrefix("MPRE")
    }

    /// Splits runs at their " • " separators.
    static func groups(_ runs: [JNode]) -> [[JNode]] {
        var out: [[JNode]] = []
        var g: [JNode] = []
        for r in runs {
            let t = r["text"].str.trimmingCharacters(in: .whitespaces)
            if t == "•" || t == "·" {
                if !g.isEmpty { out.append(g) }
                g = []
                continue
            }
            g.append(r)
        }
        if !g.isEmpty { out.append(g) }
        return out
    }

    static func groupHasArtist(_ g: [JNode]) -> Bool {
        g.contains { let b = browseOf($0); return isArtistPage(b.id, b.page) }
    }

    /// Whether the first group of a byline names what the item is
    /// ("Song • Luis Fonsi • …"): one word that leads nowhere, before an
    /// artist who leads to their page.
    static func labelled(_ gs: [[JNode]]) -> Bool {
        guard gs.count >= 2, gs[0].count == 1, !gs[0][0]["navigationEndpoint"].exists else { return false }
        return gs.dropFirst().contains(where: groupHasArtist)
    }

    /// Reads a line of a track's credits: its artists, album, length and
    /// plays. byline says the line starts with the artists; label that it
    /// starts with what the item is.
    static func fill(_ t: inout Track, runs: [JNode], byline: Bool, label: Bool) {
        var gs = groups(runs)
        if byline, gs.count > 1, label || labelled(gs) { gs.removeFirst() }
        for (gi, g) in gs.enumerated() {
            for r in g {
                let raw = r["text"].str
                if isSeparator(raw) { continue }
                let (id, page) = browseOf(r)
                if !id.isEmpty {
                    if isAlbumPage(id, page) {
                        t.album = AlbumRef(id: id, name: raw)
                    } else if isArtistPage(id, page) {
                        t.artists.append(ArtistRef(id: id, name: raw))
                    }
                    continue
                }
                if r["navigationEndpoint"].exists { continue }
                let s = raw.trimmingCharacters(in: .whitespaces)
                if let d = duration(s) {
                    t.duration = d
                } else if year(s) != nil {
                } else if looksLikeCount(s) {
                    if t.views == nil { t.views = s }
                } else if byline && gi == 0 {
                    t.artists.append(ArtistRef(id: nil, name: s))
                }
            }
        }
    }

    /// The text objects of a list item's flex columns, then of its fixed ones.
    static func columns(_ r: JNode) -> (flex: [JNode], fixed: [JNode]) {
        (r["flexColumns"].array.map { $0["musicResponsiveListItemFlexColumnRenderer", "text"] },
         r["fixedColumns"].array.map { $0["musicResponsiveListItemFixedColumnRenderer", "text"] })
    }

    static func videoType(_ v: JNode) -> String? {
        v.find("musicVideoType").string
    }

    // MARK: Tracks

    /// A song or video from a musicResponsiveListItemRenderer, as search,
    /// playlists, albums and artists list them.
    static func responsiveTrack(_ r: JNode, label: Bool = false) -> Track {
        let (flex, fixed) = columns(r)
        var t = Track(id: "", title: "")
        var we = JNode(nil)
        if let first = flex.first {
            t.title = first.text
            we = first["runs", 0, "navigationEndpoint", "watchEndpoint"]
        }
        let overlay = r["overlay", "musicItemThumbnailOverlayRenderer", "content", "musicPlayButtonRenderer", "playNavigationEndpoint", "watchEndpoint"]
        t.id = [r["playlistItemData", "videoId"], we["videoId"], overlay["videoId"], r["navigationEndpoint", "watchEndpoint", "videoId"]]
            .lazy.compactMap(\.string).first { !$0.isEmpty } ?? ""
        t.videoType = videoType(we) ?? videoType(overlay) ?? videoType(r["navigationEndpoint"])
        for (i, c) in flex.enumerated() where i > 0 {
            fill(&t, runs: c["runs"].array, byline: i == 1, label: label && i == 1)
        }
        for c in fixed {
            fill(&t, runs: c["runs"].array, byline: false, label: false)
        }
        t.thumbnail = bestThumb(r["thumbnail"])
        t.unplayable = t.id.isEmpty || r["musicItemRendererDisplayPolicy"].str == greyOut
        // An album lists a song by its music video where it has one, and
        // credits the song's own audio (MPTC+its ID): that plays.
        if t.videoType == VideoType.official, let song = creditsID(r), song != t.id {
            t.videoID = t.id
            t.id = song
            t.videoType = VideoType.song
        }
        return t
    }

    /// The video whose credits a list item's menu leads to.
    static func creditsID(_ r: JNode) -> String? {
        for be in r["menu"].findAll("browseEndpoint") {
            let id = be["browseId"].str
            if id.hasPrefix("MPTC"), id.count == 15 { return String(id.dropFirst(4)) }
        }
        return nil
    }

    /// A track of a queue: a playlistPanelVideoRenderer, or a wrapper of one
    /// with its counterpart.
    static func panelTrack(_ item: JNode) -> Track? {
        guard let (kind, v) = item.only else { return nil }
        switch kind {
        case "playlistPanelVideoRenderer":
            return panelVideo(v)
        case "playlistPanelVideoWrapperRenderer":
            var t = panelVideo(v["primaryRenderer", "playlistPanelVideoRenderer"])
            let other = v["counterpart", 0, "counterpartRenderer", "playlistPanelVideoRenderer"]
            if let id = other["videoId"].string, id != t.id, videoType(other["navigationEndpoint"]) != VideoType.song {
                t.videoID = id
            }
            return t.id.isEmpty && t.title.isEmpty ? nil : t
        default:
            return nil
        }
    }

    static func panelVideo(_ p: JNode) -> Track {
        var t = Track(id: p["videoId"].string ?? p["navigationEndpoint", "watchEndpoint", "videoId"].str, title: p["title"].text)
        t.duration = duration(p["lengthText"].text)
        t.videoType = videoType(p["navigationEndpoint"])
        fill(&t, runs: p["longBylineText", "runs"].array, byline: true, label: false)
        if t.artists.isEmpty {
            fill(&t, runs: p["shortBylineText", "runs"].array, byline: true, label: false)
        }
        t.thumbnail = bestThumb(p["thumbnail"])
        t.unplayable = t.id.isEmpty || p["unplayableText"].exists
        return t
    }

    /// A song or video from a musicTwoRowItemRenderer, as home carousels show them.
    static func twoRowTrack(_ r: JNode) -> Track {
        let we = r["navigationEndpoint", "watchEndpoint"]
        var t = Track(id: we["videoId"].str, title: r["title"].text, videoType: videoType(we))
        fill(&t, runs: r["subtitle", "runs"].array, byline: true, label: false)
        t.thumbnail = bestThumb(r["thumbnailRenderer"])
        t.unplayable = t.id.isEmpty
        return t
    }

    /// The songs and videos among items.
    static func tracks(_ items: [JNode]) -> [Track] {
        items.compactMap { item -> Track? in
            guard let (kind, v) = item.only else { return nil }
            switch kind {
            case "musicResponsiveListItemRenderer":
                if !browseOf(v).id.isEmpty, !v["playlistItemData", "videoId"].exists { return nil }
                let t = responsiveTrack(v)
                return t.title.isEmpty ? nil : t
            case "musicTwoRowItemRenderer":
                return v["navigationEndpoint", "watchEndpoint"].exists ? twoRowTrack(v) : nil
            case "playlistPanelVideoRenderer", "playlistPanelVideoWrapperRenderer":
                return panelTrack(item)
            default:
                return nil
            }
        }
    }

    // MARK: Albums, artists, playlists

    /// Whether a playlist ID browses as a playlist: mixes made on the fly
    /// (RDAMPL…, RDEM…) don't.
    static func browsablePlaylist(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        return !id.hasPrefix("RD") || id.hasPrefix("RDCLAK")
    }

    /// Reads a playlist's subtitle: who made it, how many songs it has.
    static func fill(_ p: inout PlaylistItem, runs: [JNode]) {
        for r in runs {
            let s = r["text"].str.trimmingCharacters(in: .whitespaces)
            if isSeparator(s) { continue }
            let (id, page) = browseOf(r)
            if !id.isEmpty {
                if isArtistPage(id, page), p.author == nil { p.author = s }
                continue
            }
            if let n = trackCount(s) { p.trackCount = n }
        }
    }

    /// Reads an album's subtitle: what it is, who made it, and the year it
    /// came out ("Single • Luis Fonsi • 2017").
    static func fill(_ al: inout AlbumItem, runs: [JNode]) {
        let gs = groups(runs)
        for (gi, g) in gs.enumerated() {
            let joined = JNode(["runs": g.map { $0.raw as Any }]).text.trimmingCharacters(in: .whitespaces)
            if let y = year(joined) {
                al.year = y
            } else if groupHasArtist(g) {
                for r in g {
                    let s = r["text"].str.trimmingCharacters(in: .whitespaces)
                    if isSeparator(s) { continue }
                    let (id, page) = browseOf(r)
                    if id.isEmpty || isArtistPage(id, page) {
                        al.artists.append(ArtistRef(id: id.isEmpty ? nil : id, name: s))
                    }
                }
            } else if let n = trackCount(joined) {
                al.trackCount = n
            } else if gi == 0, gs.count > 1, al.kind == nil {
                al.kind = joined
            } else if looksLikeCount(joined) || duration(joined) != nil {
            } else if !joined.isEmpty {
                al.artists.append(ArtistRef(id: nil, name: joined))
            }
        }
    }

    static func twoRowPlaylist(_ r: JNode) -> PlaylistItem? {
        let (id, page) = browseOf(r)
        var pid = ""
        if id.hasPrefix("VL") {
            pid = String(id.dropFirst(2))
        } else if page == pagePlaylist {
            pid = id
        } else if id.isEmpty {
            pid = r["navigationEndpoint", "watchPlaylistEndpoint", "playlistId"].str
        }
        guard browsablePlaylist(pid) else { return nil }
        var p = PlaylistItem(id: pid, title: r["title"].text, subtitle: r["subtitle"].text, thumbnail: bestThumb(r["thumbnailRenderer"]))
        fill(&p, runs: r["subtitle", "runs"].array)
        return p
    }

    static func twoRowAlbum(_ r: JNode) -> AlbumItem? {
        let (id, page) = browseOf(r)
        guard isAlbumPage(id, page) else { return nil }
        var al = AlbumItem(id: id, title: r["title"].text, thumbnail: bestThumb(r["thumbnailRenderer"]))
        fill(&al, runs: r["subtitle", "runs"].array)
        return al
    }

    static func twoRowArtist(_ r: JNode) -> ArtistItem? {
        let (id, page) = browseOf(r)
        guard isArtistPage(id, page) else { return nil }
        let sub = r["subtitle"].text
        return ArtistItem(id: id, name: r["title"].text, thumbnail: bestThumb(r["thumbnailRenderer"]), subtitle: sub.isEmpty ? nil : sub)
    }

    static func responsivePlaylist(_ r: JNode) -> PlaylistItem? {
        let (id, page) = browseOf(r)
        guard id.hasPrefix("VL") || page == pagePlaylist else { return nil }
        let (flex, _) = columns(r)
        var p = PlaylistItem(id: id.hasPrefix("VL") ? String(id.dropFirst(2)) : id, title: flex.first?.text ?? "", thumbnail: bestThumb(r["thumbnail"]))
        if flex.count > 1 {
            p.subtitle = flex[1].text
            let runs = flex[1]["runs"].array
            fill(&p, runs: runs)
            if p.author == nil, let first = groups(runs).first {
                let s = JNode(["runs": first.map { $0.raw as Any }]).text.trimmingCharacters(in: .whitespaces)
                if trackCount(s) == nil, !looksLikeCount(s) { p.author = s }
            }
        }
        return p.id.isEmpty ? nil : p
    }

    static func responsiveAlbum(_ r: JNode) -> AlbumItem? {
        let (id, page) = browseOf(r)
        guard isAlbumPage(id, page) else { return nil }
        let (flex, _) = columns(r)
        var al = AlbumItem(id: id, title: flex.first?.text ?? "", thumbnail: bestThumb(r["thumbnail"]))
        if flex.count > 1 { fill(&al, runs: flex[1]["runs"].array) }
        return al
    }

    static func responsiveArtist(_ r: JNode) -> ArtistItem? {
        let (id, page) = browseOf(r)
        guard isArtistPage(id, page) else { return nil }
        let (flex, _) = columns(r)
        var sub: String?
        if flex.count > 1 {
            let gs = groups(flex[1]["runs"].array)
            // "Artist • 1.2M subscribers": the label goes, the count stays.
            sub = gs.last.map { JNode(["runs": $0.map { $0.raw as Any }]).text }
        }
        return ArtistItem(id: id, name: flex.first?.text ?? "", thumbnail: bestThumb(r["thumbnail"]), subtitle: sub)
    }

    // MARK: Any item

    /// Whatever a musicTwoRowItemRenderer shows.
    static func twoRowItem(_ r: JNode) -> MusicItem? {
        if r["navigationEndpoint", "watchEndpoint"].exists {
            let t = twoRowTrack(r)
            return t.id.isEmpty ? nil : .track(t)
        }
        let (id, page) = browseOf(r)
        if isAlbumPage(id, page) { return twoRowAlbum(r).map(MusicItem.album) }
        if isArtistPage(id, page) { return twoRowArtist(r).map(MusicItem.artist) }
        return twoRowPlaylist(r).map(MusicItem.playlist)
    }

    /// Whatever a musicResponsiveListItemRenderer lists.
    static func responsiveItem(_ r: JNode) -> MusicItem? {
        let (id, page) = browseOf(r)
        if !id.isEmpty, !r["playlistItemData", "videoId"].exists {
            if isAlbumPage(id, page) { return responsiveAlbum(r).map(MusicItem.album) }
            if isArtistPage(id, page) { return responsiveArtist(r).map(MusicItem.artist) }
            if id.hasPrefix("VL") || page == pagePlaylist { return responsivePlaylist(r).map(MusicItem.playlist) }
            return nil
        }
        let t = responsiveTrack(r)
        return t.id.isEmpty || t.title.isEmpty ? nil : .track(t)
    }

    static func item(_ node: JNode) -> MusicItem? {
        guard let (kind, v) = node.only else { return nil }
        switch kind {
        case "musicTwoRowItemRenderer": return twoRowItem(v)
        case "musicResponsiveListItemRenderer": return responsiveItem(v)
        default: return nil
        }
    }

    // MARK: Pages

    /// The shelves of a sectionListRenderer's contents.
    static func shelves(_ contents: [JNode], idPrefix: String = "") -> [Shelf] {
        var out: [Shelf] = []
        for (i, c) in contents.enumerated() {
            guard let (kind, v) = c.only else { continue }
            var title = ""
            var more = JNode(nil)
            var items: [JNode] = []
            switch kind {
            case "musicCarouselShelfRenderer":
                let h = v["header", "musicCarouselShelfBasicHeaderRenderer"]
                title = h["title"].text
                more = h["title", "runs", 0, "navigationEndpoint", "browseEndpoint"]
                if !more.exists { more = h["moreContentButton", "buttonRenderer", "navigationEndpoint", "browseEndpoint"] }
                items = v["contents"].array
            case "musicShelfRenderer", "musicPlaylistShelfRenderer":
                title = v["title"].text
                more = v["title", "runs", 0, "navigationEndpoint", "browseEndpoint"]
                if !more.exists { more = v["bottomEndpoint", "browseEndpoint"] }
                items = v["contents"].array
            case "gridRenderer":
                title = v["header", "gridHeaderRenderer", "title"].text
                items = v["items"].array
            default:
                continue
            }
            let parsed = items.compactMap(item)
            guard !parsed.isEmpty else { continue }
            let rows = items.first?.only?.key == "musicResponsiveListItemRenderer"
            out.append(Shelf(id: "\(idPrefix)\(i):\(title)", title: title, items: parsed, style: rows ? .rows : .cards, moreBrowseID: more["browseId"].string))
        }
        return out
    }

    /// The token for what comes after a shelf or a list.
    static func continuation(_ v: JNode) -> String? {
        for k in ["nextContinuationData", "nextRadioContinuationData", "reloadContinuationData"] {
            if let t = v["continuations", 0, .key(k), "continuation"].string { return t }
        }
        for key in ["contents", "items", "continuationItems"] {
            if let t = v[.key(key), -1, "continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token"].string { return t }
        }
        return nil
    }

    /// The items and the next token of a continuation's answer, in either
    /// of the shapes InnerTube answers with.
    static func continued(_ resp: JNode) -> (items: [JNode], next: String?) {
        if let cc = resp["continuationContents"].only {
            let v = cc.value
            let items = v["contents"].exists ? v["contents"].array : v["items"].array
            return (items, continuation(v))
        }
        var items: [JNode] = []
        var next: String?
        for key in ["onResponseReceivedActions", "onResponseReceivedCommands"] {
            for a in resp[.key(key)].array {
                let ci = a["appendContinuationItemsAction"]
                if ci.exists {
                    items += ci["continuationItems"].array
                    next = continuation(ci)
                }
            }
        }
        return (items, next)
    }

    /// The sections of a browse: of its single column, or the tab and the
    /// secondary column of its two.
    static func sections(_ resp: JNode) -> (tab: [JNode], secondary: [JNode]) {
        let single = resp["contents", "singleColumnBrowseResultsRenderer", "tabs", 0, "tabRenderer", "content", "sectionListRenderer"]
        if single.exists { return (single["contents"].array, []) }
        let two = resp["contents", "twoColumnBrowseResultsRenderer"]
        return (two["tabs", 0, "tabRenderer", "content", "sectionListRenderer", "contents"].array,
                two["secondaryContents", "sectionListRenderer", "contents"].array)
    }

    /// The header of a playlist's or an album's page.
    static func detailHeader(_ resp: JNode, tab: [JNode]) -> JNode? {
        for c in tab {
            let h = c.find("musicResponsiveHeaderRenderer")
            if h.exists { return h }
        }
        for k in ["musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer", "musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer"] {
            let h = resp["header"].find(k)
            if h.exists { return h }
        }
        return nil
    }

    static func headerDescription(_ h: JNode) -> String? {
        let d = h["description", "musicDescriptionShelfRenderer", "description"].text
        let s = d.isEmpty ? h["description"].text : d
        return s.isEmpty ? nil : s
    }

    /// The items of the first shelf of tracks among sections, and the token for more.
    static func trackShelf(_ sections: [JNode]) -> (items: [JNode], next: String?) {
        for c in sections {
            guard let (kind, v) = c.only else { continue }
            if kind == "musicPlaylistShelfRenderer" || kind == "musicShelfRenderer" {
                return (v["contents"].array, continuation(v))
            }
        }
        return ([], nil)
    }
}
