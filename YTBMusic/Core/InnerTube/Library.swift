import Foundation

/// Who is signed in.
struct Account: Codable, Hashable, Sendable {
    var name: String
    var handle: String?
    /// Their channel (UC…), which credits the playlists they made.
    var channelID: String?
    var avatar: String?
}

enum AddResult: Sendable {
    case added
    case alreadyThere
}

/// The signed-in listener's side of YouTube Music: their account, library,
/// likes and playlists. Everything here needs `Auth` to have cookies.
extension YTMusic {
    /// The playlist of the songs the listener likes.
    static let likedPlaylistID = "LM"

    /// Who the cookies belong to, or nil when they are nobody's (expired).
    static func account() async throws -> Account? {
        guard Auth.shared.isSignedIn else { return nil }
        let resp = try await InnerTube.call("account/account_menu", [:])
        let actions = resp["actions"]
        guard let header = actions.array.lazy
            .map({ $0["openPopupAction", "popup", "multiPageMenuRenderer", "header", "activeAccountHeaderRenderer"] })
            .first(where: \.exists)
        else { return nil }
        let handle = header["channelHandle"].text
        let channel = actions.findAll("browseEndpoint").lazy.compactMap { $0["browseId"].string }.first { $0.hasPrefix("UC") }
        return Account(
            name: header["accountName"].text,
            handle: handle.isEmpty ? nil : handle,
            channelID: channel,
            avatar: Parse.bestThumb(header["accountPhoto"])
        )
    }

    // MARK: Library

    /// The playlists in the listener's library, made or saved, without
    /// their liked songs, which show on their own.
    static func libraryPlaylists() async throws -> [PlaylistItem] {
        var seen = Set<String>()
        return try await libraryItems("FEmusic_liked_playlists").compactMap { node -> PlaylistItem? in
            guard let (kind, v) = node.only else { return nil }
            let p = kind == "musicTwoRowItemRenderer" ? Parse.twoRowPlaylist(v) : Parse.responsivePlaylist(v)
            guard let p, p.id != likedPlaylistID, seen.insert(p.id).inserted else { return nil }
            // YouTube Music's own mixes saved to the library credit no one.
            if p.id.hasPrefix("RDCLAK"), p.author == nil { return nil }
            return p
        }
    }

    /// The albums saved to the listener's library, lately saved first.
    static func libraryAlbums() async throws -> [AlbumItem] {
        var seen = Set<String>()
        return try await libraryItems("FEmusic_liked_albums").compactMap { node -> AlbumItem? in
            guard let (kind, v) = node.only else { return nil }
            let a = kind == "musicTwoRowItemRenderer" ? Parse.twoRowAlbum(v) : Parse.responsiveAlbum(v)
            guard let a, seen.insert(a.id).inserted else { return nil }
            return a
        }
    }

    /// The video IDs of the songs the listener likes, up to a thousand or so.
    static func likedIDs() async throws -> Set<String> {
        var page = try await playlist(likedPlaylistID)
        var ids = Set<String>()
        func add(_ tracks: [Track]) {
            for t in tracks {
                ids.insert(t.id)
                if let v = t.videoID { ids.insert(v) }
            }
        }
        add(page.tracks)
        for _ in 0..<10 {
            guard let token = page.continuation else { break }
            let more = try await playlistMore(token)
            add(more.tracks)
            page.continuation = more.next
        }
        return ids
    }

    static func like(_ videoID: String, _ like: Bool) async throws {
        _ = try await InnerTube.call(like ? "like/like" : "like/removelike", ["target": ["videoId": videoID]])
    }

    static func followArtist(_ channelID: String, _ follow: Bool) async throws {
        _ = try await InnerTube.call(follow ? "subscription/subscribe" : "subscription/unsubscribe", ["channelIds": [channelID]])
    }

    static func followedArtists() async throws -> [ArtistItem] {
        try await libraryItems("FEmusic_library_corpus_artists").compactMap { node in
            guard let (kind, v) = node.only else { return nil }
            return kind == "musicTwoRowItemRenderer" ? Parse.twoRowArtist(v) : Parse.responsiveArtist(v)
        }
    }

    /// What the listener played lately, a shelf a day: "Today", "Yesterday"…
    static func history() async throws -> [Shelf] {
        let resp = try await InnerTube.call("browse", ["browseId": "FEmusic_history"])
        return Parse.shelves(Parse.sections(resp).tab, idPrefix: "history-")
    }

    // MARK: Playlists

    /// Makes a private playlist of the listener's.
    static func createPlaylist(_ title: String, with videoID: String? = nil) async throws -> PlaylistItem {
        var body: [String: Any] = ["title": title, "description": "", "privacyStatus": "PRIVATE"]
        if let videoID { body["videoIds"] = [videoID] }
        let resp = try await InnerTube.call("playlist/create", body)
        guard let id = resp["playlistId"].string else { throw MusicError.empty }
        return PlaylistItem(id: id, title: title, isMine: true)
    }

    static func addToPlaylist(_ playlistID: String, videoID: String) async throws -> AddResult {
        let resp = try await InnerTube.call("browse/edit_playlist", [
            "playlistId": playlistID.hasPrefix("VL") ? String(playlistID.dropFirst(2)) : playlistID,
            "actions": [["action": "ACTION_ADD_VIDEO", "addedVideoId": videoID, "dedupeOption": "DEDUPE_OPTION_CHECK"]],
        ])
        if resp["status"].str == "STATUS_SUCCEEDED" { return .added }
        if resp.find("confirmDialogRenderer").exists || resp.find("dedupeDialog").exists { return .alreadyThere }
        throw MusicError.unavailable("没能加入歌单")
    }

    // MARK: History

    /// Tells YouTube the listener played a song, as its web player does a
    /// few seconds in, so it shows in their history and shapes what is
    /// recommended to them. The stream itself comes from elsewhere; this
    /// asks the signed-in player only for where to report.
    static func registerPlayback(_ videoID: String) async throws {
        guard Auth.shared.isSignedIn else { return }
        let resp = try await InnerTube.call("player", ["videoId": videoID, "contentCheckOk": true, "racyCheckOk": true])
        guard let base = resp["playbackTracking", "videostatsPlaybackUrl", "baseUrl"].string,
              var comps = URLComponents(string: base)
        else { return }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let cpn = String((0..<16).map { _ in alphabet.randomElement()! })
        comps.queryItems = (comps.queryItems ?? []) + [
            URLQueryItem(name: "ver", value: "2"),
            URLQueryItem(name: "c", value: "WEB_REMIX"),
            URLQueryItem(name: "cpn", value: cpn),
        ]
        guard let url = comps.url else { return }
        var req = URLRequest(url: url)
        req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        Auth.shared.sign(&req, origin: "https://music.youtube.com")
        _ = try await InnerTube.session.data(for: req)
    }

    // MARK: -

    /// The items of a library page, following its continuations: a grid
    /// of cards or a shelf of rows.
    private static func libraryItems(_ browseID: String, max: Int = 500) async throws -> [JNode] {
        let resp = try await InnerTube.call("browse", ["browseId": browseID])
        var items: [JNode] = []
        var token: String?
        for c in Parse.sections(resp).tab {
            guard let (kind, v) = c.only else { continue }
            switch kind {
            case "gridRenderer":
                items += v["items"].array
            case "musicShelfRenderer", "musicPlaylistShelfRenderer", "musicCarouselShelfRenderer":
                items += v["contents"].array
            default:
                continue
            }
            if let t = Parse.continuation(v) { token = t }
        }
        for _ in 0..<20 {
            guard let t = token, items.count < max else { break }
            let more = try await InnerTube.call("browse", ["continuation": t])
            let (its, next) = Parse.continued(more)
            if its.isEmpty { break }
            items += its
            token = next
        }
        return items
    }
}
