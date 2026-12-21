import Foundation
import WatchConnectivity

/// The phone's side of the watch app. Activated at launch, since a
/// message from the watch may be what launches the app, in the background;
/// each message is answered on the main actor.
final class WatchLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchLink()

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}

    func sessionDidBecomeInactive(_ session: WCSession) {}

    /// Another watch took over: talk to it.
    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        // Called once, from wherever the answer is made.
        nonisolated(unsafe) let reply = replyHandler
        Task { @MainActor in
            reply(await WatchService.answer(data))
        }
    }
}

/// What the watch is told: albums to choose from, and an album played.
@MainActor
enum WatchService {
    static func answer(_ data: Data) async -> Data {
        let reply: WatchReply
        do {
            switch try JSONDecoder().decode(WatchRequest.self, from: data) {
            case .shelf(let kind):
                reply = WatchReply(shelf: try await shelf(kind))
            case .play(let id):
                try await play(albumID: id)
                reply = WatchReply()
            }
        } catch {
            reply = WatchReply(error: error.localizedDescription)
        }
        return (try? JSONEncoder().encode(reply)) ?? Data()
    }

    static func shelf(_ kind: WatchShelf.Kind) async throws -> WatchShelf {
        switch kind {
        case .recent:
            let albums = RecentAlbums.shared.entries.prefix(10).map {
                album(id: $0.id, title: $0.title, subtitle: names($0.artists), thumbnail: $0.thumbnail)
            }
            return make(kind, "最近播放", albums, empty: "在 iPhone 上播放过的专辑会出现在这里")
        case .saved:
            guard Session.shared.isSignedIn else {
                return make(kind, "收藏的专辑", [], empty: "在 iPhone 上登录 YouTube 后可见")
            }
            let albums = try await YTMusic.libraryAlbums().map {
                album(id: $0.id, title: $0.title, subtitle: names($0.artists), thumbnail: $0.thumbnail)
            }
            return make(kind, "收藏的专辑", albums, empty: "资料库里还没有专辑")
        case .artist:
            guard let artist = Player.shared.current?.artists.first(where: { $0.id != nil }), let id = artist.id else {
                return make(kind, "歌手的专辑", [], empty: "iPhone 上没有在播放的歌")
            }
            let page = try await YTMusic.artist(id)
            var seen = Set<String>()
            // Albums, then singles and EPs, as the artist's page shelves them.
            let albums = page.shelves.flatMap(\.items).compactMap { item -> WatchAlbum? in
                guard case .album(let a) = item, seen.insert(a.id).inserted else { return nil }
                let line = [a.kind, a.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
                return album(id: a.id, title: a.title, subtitle: line, thumbnail: a.thumbnail)
            }
            return make(kind, "\(page.artist.name)的专辑", albums, empty: "没有找到这位歌手的专辑")
        }
    }

    /// Plays an album from its first song, and keeps it among the recent.
    static func play(albumID: String) async throws {
        let page = try await YTMusic.album(albumID)
        guard page.tracks.contains(where: { !$0.unplayable }) else { throw MusicError.empty }
        Player.shared.play(page.tracks, from: PlaySource(kind: .album, ref: albumID, title: page.album.title))
        RecentAlbums.shared.note(page.album)
    }

    private static func make(_ kind: WatchShelf.Kind, _ title: String, _ albums: [WatchAlbum], empty: String) -> WatchShelf {
        WatchShelf(kind: kind, title: title, albums: Array(albums.prefix(watchShelfLimit)), note: albums.isEmpty ? empty : nil)
    }

    private static func album(id: String, title: String, subtitle: String, thumbnail: String?) -> WatchAlbum {
        WatchAlbum(id: id, title: title, subtitle: subtitle, artwork: Artwork.url(thumbnail, size: 96))
    }

    private static func names(_ artists: [ArtistRef]) -> String {
        artists.map(\.name).joined(separator: ", ")
    }
}
