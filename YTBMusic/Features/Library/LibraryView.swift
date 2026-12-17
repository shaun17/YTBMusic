import SwiftUI

enum LibraryRoute: Hashable {
    case history, artists, albums, cached
}

struct LibraryView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @State private var newTitle = ""
    @State private var showsNew = false
    @State private var confirmsSignOut = false

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.libraryPath) {
            Group {
                if let account = session.account {
                    signedIn(account)
                } else {
                    signedOut
                }
            }
            .navigationTitle("资料库")
            .musicDestinations()
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .history: HistoryView()
                case .artists: FollowedArtistsView()
                case .albums: SavedAlbumsView()
                case .cached: CachedSongsView()
                }
            }
        }
    }

    private var signedOut: some View {
        List {
            Section { cachedLink }
            Section {
                ContentUnavailableView {
                    Label("登录 YouTube", systemImage: "person.crop.circle")
                } description: {
                    Text("登录后能看到你的歌单、喜欢的歌曲、播放记录和关注的歌手，首页推荐也会按你的口味来。")
                } actions: {
                    Button("登录") { router.showsLogin = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    Text("第三方客户端登录 Google 账号有一定风控风险，介意的话可以用小号。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .listRowBackground(Color.clear)
            }
        }
    }

    /// The songs on disk: there signed in or not, and what plays offline.
    private var cachedLink: some View {
        NavigationLink(value: LibraryRoute.cached) {
            LabeledContent {
                let count = AudioCacheIndex.shared.tracks.count
                if count > 0 { Text(count, format: .number) }
            } label: {
                Label("已缓存", systemImage: "arrow.down.circle")
            }
        }
    }

    private func signedIn(_ account: Account) -> some View {
        List {
            Section {
                HStack(spacing: 14) {
                    ArtworkView(url: Artwork.url(account.avatar, size: 160), circle: true)
                        .frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name).font(.headline)
                        if let handle = account.handle {
                            Text(handle).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                cachedLink
                NavigationLink(value: Route.playlist(YTMusic.likedPlaylistID)) {
                    // The count as the row's value, not a badge: a badge
                    // goes after the chevron and pushes it out of line.
                    LabeledContent {
                        if !session.likedIDs.isEmpty {
                            Text(session.likedIDs.count, format: .number)
                        }
                    } label: {
                        Label("喜欢的歌曲", systemImage: "heart.fill")
                    }
                }
                NavigationLink(value: LibraryRoute.albums) {
                    Label("专辑", systemImage: "square.stack")
                }
                NavigationLink(value: LibraryRoute.history) {
                    Label("播放记录", systemImage: "clock.arrow.circlepath")
                }
                NavigationLink(value: LibraryRoute.artists) {
                    Label("关注的歌手", systemImage: "music.microphone")
                }
            }
            Section {
                ForEach(session.playlists) { p in
                    NavigationLink(value: Route.playlist(p.id)) {
                        HStack(spacing: 12) {
                            ArtworkView(url: Artwork.url(p.thumbnail, size: 120), cornerRadius: 5)
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(p.title).lineLimit(1)
                                Text(p.isMine ? "我的歌单" : (p.author ?? p.subtitle ?? "歌单"))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                if session.playlists.isEmpty {
                    if session.loadingLibrary {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("资料库里还没有歌单").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("歌单")
            }
        }
        .refreshable { await session.refreshLibrary() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("新建歌单", systemImage: "plus") { showsNew = true }
                    Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        confirmsSignOut = true
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .alert("新建歌单", isPresented: $showsNew) {
            TextField("歌单名称", text: $newTitle)
            Button("新建") {
                let title = newTitle.trimmingCharacters(in: .whitespaces)
                newTitle = ""
                guard !title.isEmpty else { return }
                Task { router.toast = await session.create(title, with: nil) }
            }
            Button("取消", role: .cancel) { newTitle = "" }
        } message: {
            Text("新歌单默认只有你自己能看到。")
        }
        .confirmationDialog("退出登录？", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { session.signOut() }
        } message: {
            Text("这台设备上保存的 YouTube 登录信息会被清除。")
        }
    }
}

// MARK: - History

struct HistoryView: View {
    @State private var shelves: [Shelf]?
    @State private var error: Error?
    @Environment(Player.self) private var player

    var body: some View {
        List {
            ForEach(shelves ?? []) { shelf in
                Section(shelf.title) {
                    ForEach(Array(shelf.tracks.enumerated()), id: \.offset) { i, t in
                        TrackRow(track: t) { player.play(shelf.tracks, at: i) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if shelves == nil {
                LoadStateView(error: error, retry: load)
            } else if shelves?.isEmpty == true {
                ContentUnavailableView("还没有播放记录", systemImage: "clock")
            }
        }
        .refreshable { await load() }
        .navigationTitle("播放记录")
        .task { if shelves == nil { await load() } }
    }

    private func load() async {
        error = nil
        do { shelves = try await YTMusic.history() } catch { if !error.isCancellation { self.error = error } }
    }
}

// MARK: - Followed artists

struct FollowedArtistsView: View {
    @State private var artists: [ArtistItem]?
    @State private var error: Error?

    var body: some View {
        List(artists ?? []) { a in
            ItemRow(item: .artist(a)) { _ in }
        }
        .listStyle(.plain)
        .overlay {
            if artists == nil {
                LoadStateView(error: error, retry: load)
            } else if artists?.isEmpty == true {
                ContentUnavailableView("还没有关注的歌手", systemImage: "music.microphone")
            }
        }
        .refreshable { await load() }
        .navigationTitle("关注的歌手")
        .task { if artists == nil { await load() } }
    }

    private func load() async {
        error = nil
        do { artists = try await YTMusic.followedArtists() } catch { if !error.isCancellation { self.error = error } }
    }
}

// MARK: - Saved albums

struct SavedAlbumsView: View {
    @State private var albums: [AlbumItem]?
    @State private var error: Error?

    var body: some View {
        List(albums ?? []) { a in
            ItemRow(item: .album(a)) { _ in }
        }
        .listStyle(.plain)
        .overlay {
            if albums == nil {
                LoadStateView(error: error, retry: load)
            } else if albums?.isEmpty == true {
                ContentUnavailableView("还没有收藏的专辑", systemImage: "square.stack")
            }
        }
        .refreshable { await load() }
        .navigationTitle("专辑")
        .task { if albums == nil { await load() } }
    }

    private func load() async {
        error = nil
        do { albums = try await YTMusic.libraryAlbums() } catch { if !error.isCancellation { self.error = error } }
    }
}

// MARK: - Add to playlist

struct AddToPlaylistSheet: View {
    let track: Track

    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var newTitle = ""
    @State private var showsNew = false
    @State private var working = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        ArtworkView(url: track.artwork(120), cornerRadius: 5).frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).lineLimit(1)
                            Text(track.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                Section {
                    Button { showsNew = true } label: {
                        Label("新建歌单", systemImage: "plus")
                    }
                    ForEach(session.myPlaylists) { p in
                        Button {
                            add(to: p)
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: Artwork.url(p.thumbnail, size: 120), cornerRadius: 5)
                                    .frame(width: 44, height: 44)
                                Text(p.title).foregroundStyle(.primary).lineLimit(1)
                            }
                        }
                    }
                    if session.myPlaylists.isEmpty, session.loadingLibrary {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                } header: {
                    Text("我的歌单")
                }
            }
            .disabled(working)
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .alert("新建歌单", isPresented: $showsNew) {
                TextField("歌单名称", text: $newTitle)
                Button("新建并加入") {
                    let title = newTitle.trimmingCharacters(in: .whitespaces)
                    newTitle = ""
                    guard !title.isEmpty else { return }
                    working = true
                    Task {
                        router.toast = await session.create(title, with: track)
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) { newTitle = "" }
            }
        }
        .presentationDetents([.medium, .large])
        .task { if session.playlists.isEmpty { await session.refreshLibrary() } }
    }

    private func add(to p: PlaylistItem) {
        working = true
        Task {
            router.toast = await session.add(track, to: p)
            dismiss()
        }
    }
}
