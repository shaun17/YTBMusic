import SwiftUI

enum Route: Hashable {
    case album(String)
    case artist(String)
    case playlist(String)
    /// The songs the home page leads with.
    case quickPicks([Track])

    init?(_ item: MusicItem) {
        switch item {
        case .album(let a): self = .album(a.id)
        case .artist(let a): self = .artist(a.id)
        case .playlist(let p): self = .playlist(p.id)
        case .track: return nil
        }
    }
}

enum AppTab: Hashable {
    case home, library, search
}

/// Where the app is: which tab, and how deep each tab's stack goes, so a
/// song's menu or the player can open a page in the tab on show.
@MainActor
@Observable
final class Router {
    var tab: AppTab = .home
    var homePath = NavigationPath()
    var searchPath = NavigationPath()
    var libraryPath = NavigationPath()
    var showsPlayer = false
    var showsSettings = false
    var showsLogin = false
    /// The song whose "add to playlist" sheet shows.
    var addToPlaylistTrack: Track?
    /// A word on how something went, shown a few seconds.
    var toast: String?
    /// The panel the full player opens on.
    var playerPanel: NowPlayingView.Panel = .artwork
    /// A search to run when the search tab shows.
    var pendingSearch: String?

    func open(_ route: Route) {
        showsPlayer = false
        switch tab {
        case .home: homePath.append(route)
        case .search: searchPath.append(route)
        case .library: libraryPath.append(route)
        }
    }
}

extension View {
    func musicDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .album(let id): AlbumView(id: id)
            case .artist(let id): ArtistView(id: id)
            case .playlist(let id): PlaylistView(id: id)
            case .quickPicks(let tracks): QuickPicksView(tracks: tracks)
            }
        }
    }
}
