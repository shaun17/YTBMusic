import Foundation
import Observation
import WebKit

/// The signed-in listener, as the app shows them: their account, the songs
/// they like and the playlists in their library. Likes change here first
/// and on YouTube behind them, back again if YouTube refuses.
@MainActor
@Observable
final class Session {
    static let shared = Session()

    private(set) var account: Account?
    private(set) var likedIDs: Set<String> = []
    private(set) var playlists: [PlaylistItem] = []
    private(set) var loadingLibrary = false
    /// Said once, when the cookies kept from before turn out expired.
    var notice: String?

    var isSignedIn: Bool { account != nil }
    var myPlaylists: [PlaylistItem] { playlists.filter(\.isMine) }

    private let accountKey = "account"

    private init() {
        if Auth.shared.isSignedIn,
           let data = UserDefaults.standard.data(forKey: accountKey),
           let saved = try? JSONDecoder().decode(Account.self, from: data) {
            account = saved
        }
    }

    /// At launch: checks the kept cookies are still someone's, and loads
    /// their library.
    func restore() async {
        guard Auth.shared.isSignedIn else {
            account = nil
            return
        }
        do {
            guard let fresh = try await YTMusic.account() else {
                signOut()
                notice = "YouTube 登录已过期，请重新登录"
                return
            }
            setAccount(fresh)
            if Player.shared.quality == .high {
                Task.detached(priority: .utility) { await PlayerSolver.shared.prepare() }
            }
        } catch {
            // Offline, most likely: the account kept stands for now.
            if account == nil { return }
        }
        await refreshLibrary()
    }

    /// Signs in with the cookies a sign-in left, if they are someone's.
    func signIn(cookies: String) async -> Bool {
        guard Auth.shared.setCookies(cookies) else { return false }
        guard let fresh = try? await YTMusic.account() else {
            Auth.shared.signOut()
            return false
        }
        setAccount(fresh)
        Player.shared.accountChanged()
        NotificationCenter.default.post(name: .catalogChanged, object: nil)
        await refreshLibrary()
        return true
    }

    func signOut() {
        Auth.shared.signOut()
        account = nil
        likedIDs = []
        playlists = []
        UserDefaults.standard.removeObject(forKey: accountKey)
        Player.shared.accountChanged()
        Task { await Self.clearWebCookies() }
        NotificationCenter.default.post(name: .catalogChanged, object: nil)
    }

    func refreshLibrary() async {
        guard isSignedIn else { return }
        loadingLibrary = true
        defer { loadingLibrary = false }
        async let liked = try? YTMusic.likedIDs()
        async let lists = try? YTMusic.libraryPlaylists()
        if let ids = await liked { likedIDs = ids }
        if let ps = await lists { playlists = ps.map(markMine) }
    }

    // MARK: Likes

    func isLiked(_ track: Track) -> Bool {
        likedIDs.contains(track.id) || track.videoID.map(likedIDs.contains) == true
    }

    func toggleLike(_ track: Track) {
        let like = !isLiked(track)
        setLiked(track, like)
        Task {
            do {
                try await YTMusic.like(track.id, like)
            } catch {
                setLiked(track, !like)
                notice = "没能\(like ? "喜欢" : "取消喜欢")：\(error.localizedDescription)"
            }
        }
    }

    private func setLiked(_ track: Track, _ liked: Bool) {
        if liked {
            likedIDs.insert(track.id)
        } else {
            likedIDs.remove(track.id)
            if let v = track.videoID { likedIDs.remove(v) }
        }
    }

    // MARK: Playlists

    /// Adds a song to one of the listener's playlists and says how it went.
    func add(_ track: Track, to playlist: PlaylistItem) async -> String {
        do {
            switch try await YTMusic.addToPlaylist(playlist.id, videoID: track.id) {
            case .added: return "已加入《\(playlist.title)》"
            case .alreadyThere: return "《\(playlist.title)》里已经有这首了"
            }
        } catch {
            return "没能加入歌单：\(error.localizedDescription)"
        }
    }

    /// Makes a playlist with the song in it.
    func create(_ title: String, with track: Track?) async -> String {
        do {
            let p = try await YTMusic.createPlaylist(title, with: track?.id)
            playlists.insert(p, at: 0)
            return track == nil ? "已新建歌单《\(title)》" : "已新建《\(title)》并加入这首歌"
        } catch {
            return "没能新建歌单：\(error.localizedDescription)"
        }
    }

    // MARK: -

    private func setAccount(_ a: Account) {
        account = a
        if let data = try? JSONEncoder().encode(a) { UserDefaults.standard.set(data, forKey: accountKey) }
    }

    /// Whether a playlist is the listener's own: credited to them, or
    /// naming them where it says who made it.
    private func markMine(_ p: PlaylistItem) -> PlaylistItem {
        guard let a = account else { return p }
        var p = p
        let names = [a.name, a.handle].compactMap { $0 }.filter { !$0.isEmpty }
        p.isMine = p.author.map(names.contains) == true
            || (p.author == nil && names.contains { p.subtitle?.contains($0) == true })
        return p
    }

    /// Forgets the sign-in the web view keeps, so the next one starts fresh.
    private static func clearWebCookies() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records)
    }
}

extension Notification.Name {
    /// What YouTube shows changed: another region, another listener.
    static let catalogChanged = Notification.Name("catalogChanged")
}
