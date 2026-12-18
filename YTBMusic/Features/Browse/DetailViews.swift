import SwiftUI

/// The top of an album's or a playlist's page: its cover, what it is, and
/// buttons to play it.
struct DetailHeader<Credits: View>: View {
    let artwork: URL?
    let title: String
    let subtitle: String?
    let description: String?
    let canPlay: Bool
    let play: () -> Void
    let shuffle: () -> Void
    @ViewBuilder let credits: () -> Credits

    @State private var expanded = false

    var body: some View {
        VStack(spacing: 12) {
            ArtworkView(url: artwork, cornerRadius: 10)
                .frame(width: 230, height: 230)
                .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
                .padding(.top, 8)
            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            credits()
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let description, !description.isEmpty {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 3)
                    .multilineTextAlignment(.center)
                    .onTapGesture { withAnimation { expanded.toggle() } }
            }
            HStack(spacing: 12) {
                Button(action: play) {
                    // White by hand: in a List the symbol takes the tint,
                    // the button's own red, and disappears into it.
                    Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.borderedProminent)
                Button(action: shuffle) {
                    Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .disabled(!canPlay)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}

// MARK: - Playlist

struct PlaylistView: View {
    let id: String

    @State private var page: PlaylistPage?
    @State private var error: Error?
    @State private var loadingMore = false
    @Environment(Player.self) private var player

    var body: some View {
        List {
            if let page {
                DetailHeader(
                    artwork: Artwork.url(page.playlist.thumbnail, size: 600),
                    title: page.playlist.title,
                    subtitle: page.playlist.subtitle,
                    description: page.description,
                    canPlay: !page.tracks.isEmpty,
                    play: { player.play(page.tracks, from: source(page)) },
                    shuffle: { player.shuffle(page.tracks, from: source(page)) }
                ) {
                    if let author = page.playlist.author {
                        Text(author).font(.headline).foregroundStyle(Color.accentColor)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())

                ForEach(Array(page.tracks.enumerated()), id: \.offset) { i, t in
                    TrackRow(track: t) { player.play(page.tracks, at: i, from: source(page)) }
                }
                if page.continuation != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .task { await loadMore() }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if page == nil { LoadStateView(error: error, retry: load) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { await load() } }
    }

    private func load() async {
        error = nil
        do { page = try await YTMusic.playlist(id) } catch { if !error.isCancellation { self.error = error } }
    }

    private func loadMore() async {
        guard !loadingMore, let token = page?.continuation else { return }
        loadingMore = true
        defer { loadingMore = false }
        guard let more = try? await YTMusic.playlistMore(token) else {
            page?.continuation = nil
            return
        }
        page?.tracks += more.tracks
        page?.continuation = more.next
    }

    private func source(_ page: PlaylistPage) -> PlaySource {
        PlaySource(kind: .playlist, ref: page.playlist.id, title: page.playlist.title)
    }
}

// MARK: - Album

struct AlbumView: View {
    let id: String

    @State private var page: AlbumPage?
    @State private var error: Error?
    @Environment(Player.self) private var player

    var body: some View {
        List {
            if let page {
                DetailHeader(
                    artwork: Artwork.url(page.album.thumbnail, size: 600),
                    title: page.album.title,
                    subtitle: albumLine(page.album),
                    description: page.description,
                    canPlay: !page.tracks.isEmpty,
                    play: { played(page); player.play(page.tracks, from: source(page)) },
                    shuffle: { played(page); player.shuffle(page.tracks, from: source(page)) }
                ) {
                    ArtistLinks(artists: page.album.artists)
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())

                ForEach(Array(page.tracks.enumerated()), id: \.offset) { i, t in
                    TrackRow(track: t, leading: .number(i + 1)) { played(page); player.play(page.tracks, at: i, from: source(page)) }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if page == nil { LoadStateView(error: error, retry: load) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { await load() } }
    }

    /// Played as an album: kept among the recent, for the watch.
    private func played(_ page: AlbumPage) {
        RecentAlbums.shared.note(page.album)
    }

    private func source(_ page: AlbumPage) -> PlaySource {
        PlaySource(kind: .album, ref: id, title: page.album.title)
    }

    private func albumLine(_ al: AlbumItem) -> String {
        var parts: [String] = []
        if let kind = al.kind { parts.append(kind) }
        if let year = al.year { parts.append(String(year)) }
        if let n = al.trackCount { parts.append("\(n) 首") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        error = nil
        do { page = try await YTMusic.album(id) } catch { if !error.isCancellation { self.error = error } }
    }
}

/// An album's artists, each leading to their page.
struct ArtistLinks: View {
    let artists: [ArtistRef]

    @Environment(Router.self) private var router

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(artists.enumerated()), id: \.offset) { i, a in
                if i > 0 { Text("、").foregroundStyle(.secondary) }
                if let id = a.id {
                    // A button, not a link: in a list a link becomes a whole row.
                    Button(a.name) { router.open(.artist(id)) }
                        .foregroundStyle(Color.accentColor)
                        .buttonStyle(.borderless)
                } else {
                    Text(a.name)
                }
            }
        }
        .font(.headline)
    }
}

// MARK: - Artist

struct ArtistView: View {
    let id: String

    @State private var page: ArtistPage?
    @State private var error: Error?
    @State private var expanded = false
    @State private var following: Bool?
    @Environment(Player.self) private var player
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router

    var body: some View {
        ScrollView {
            if let page {
                VStack(alignment: .leading, spacing: 28) {
                    header(page)
                    if !page.topSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("热门歌曲").font(.title3.bold())
                                Spacer()
                                if let pid = page.songsPlaylistID {
                                    NavigationLink("全部", value: Route.playlist(pid))
                                        .font(.subheadline)
                                }
                            }
                            .padding(.bottom, 6)
                            ForEach(Array(page.topSongs.enumerated()), id: \.offset) { i, t in
                                TrackRow(track: t) { player.play(page.topSongs, at: i, from: PlaySource(kind: .artist, ref: page.artist.name, title: page.artist.name)) }
                                    .padding(.vertical, 4)
                            }
                        }
                        .padding(.horizontal)
                    }
                    ForEach(page.shelves) { shelf in
                        ShelfView(shelf: shelf)
                    }
                    if let d = page.description {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("简介").font(.title3.bold())
                            Text(d)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(expanded ? nil : 4)
                                .onTapGesture { withAnimation { expanded.toggle() } }
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .overlay {
            if page == nil { LoadStateView(error: error, retry: load) }
        }
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { await load() } }
    }

    private func header(_ page: ArtistPage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ArtworkView(url: Artwork.url(page.banner ?? page.artist.thumbnail, size: 1200), cornerRadius: 0)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(page.artist.name).font(.largeTitle.bold())
                        if let s = page.subscribers {
                            Text("\(s) 位订阅者").font(.subheadline).opacity(0.85)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding()
                }
            // As on YouTube Music: their songs shuffled, and their radio,
            // both without end; the top songs and a radio of the first of
            // them when the page names neither.
            HStack(spacing: 12) {
                Button {
                    if let mix = page.shuffle {
                        player.startMix(mix, of: page.artist.name)
                    } else {
                        player.play(page.topSongs, from: PlaySource(kind: .artist, ref: page.artist.name, title: page.artist.name))
                    }
                } label: {
                    mixLabel(page.shuffle, of: page.artist.name,
                             "播放", icon: page.shuffle == nil ? "play.fill" : "shuffle", spinner: .white)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.borderedProminent)
                .disabled(page.shuffle == nil && page.topSongs.isEmpty)
                Button {
                    if let mix = page.radio {
                        player.startMix(mix, of: page.artist.name)
                    } else if let first = page.topSongs.first {
                        player.startRadio(from: first)
                    }
                } label: {
                    mixLabel(page.radio, of: page.artist.name, "电台", icon: "dot.radiowaves.left.and.right", spinner: .accentColor)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(page.radio == nil && page.topSongs.isEmpty)
                if session.isSignedIn, let following {
                    Button {
                        toggleFollow(page.artist.id, !following)
                    } label: {
                        Image(systemName: following ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.plus")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.bordered)
                    .tint(following ? .secondary : .accentColor)
                    .accessibilityLabel(following ? "已关注" : "关注")
                }
            }
            .controlSize(.large)
            .padding(.horizontal)
        }
    }

    /// A button's words, with a spinner for its icon while its first songs come.
    @ViewBuilder
    private func mixLabel(_ mix: Mix?, of artist: String, _ title: String, icon: String, spinner: Color) -> some View {
        if let mix, player.startingStation == .artist(artist, mix) {
            Label { Text(title) } icon: { ProgressView().controlSize(.small).tint(spinner) }
        } else {
            Label(title, systemImage: icon)
        }
    }

    private func load() async {
        error = nil
        do {
            page = try await YTMusic.artist(id)
            following = page?.subscribed
        } catch { if !error.isCancellation { self.error = error } }
    }

    private func toggleFollow(_ channel: String, _ follow: Bool) {
        following = follow
        Task {
            do {
                try await YTMusic.followArtist(channel, follow)
                router.toast = follow ? "已关注" : "已取消关注"
            } catch {
                following = !follow
                router.toast = "没能\(follow ? "关注" : "取消关注")：\(error.localizedDescription)"
            }
        }
    }
}
