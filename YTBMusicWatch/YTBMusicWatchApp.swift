import SwiftUI
import WatchKit

@main
struct YTBMusicWatchApp: App {
    init() {
        // Activated at launch, so the first request needn't wait for it.
        _ = PhoneLink.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

/// Two pages, one above the other: what the phone plays, with the
/// system's controls (the crown sets the volume), and albums to play next.
struct ContentView: View {
    enum Page { case playing, albums }

    @State private var page: Page = .playing

    var body: some View {
        TabView(selection: $page) {
            NowPlayingView()
                .tag(Page.playing)
            AlbumsView(visible: page == .albums) {
                withAnimation { page = .playing }
            }
            .tag(Page.albums)
        }
        .tabViewStyle(.verticalPage)
    }
}
