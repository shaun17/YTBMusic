import SwiftUI

@main
struct YTBMusicApp: App {
    @State private var router = Router()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Early: the watch's message may be what launched the app.
        WatchLink.shared.activate()
        // Watching the network from the start: offline, nothing is asked of it.
        _ = AppNetwork.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(Player.shared)
                .environment(Session.shared)
                .environment(router)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .background: Player.shared.persist()
            case .active:
                Player.shared.cameBack()
                InnerTube.warmUp()
                AppNetwork.shared.recheck()
            default: break
            }
        }
    }
}

struct RootView: View {
    @Environment(Router.self) private var router
    @Environment(Player.self) private var player
    @Namespace private var playerZoom

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab("首页", systemImage: "house.fill", value: AppTab.home) {
                HomeView()
            }
            Tab("资料库", systemImage: "books.vertical.fill", value: AppTab.library) {
                LibraryView()
            }
            Tab("搜索", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                SearchView()
            }
        }
        // Tapped, the widget opens the app on what it shows.
        .onOpenURL { url in
            if url == WidgetState.playerURL, player.current != nil { router.showsPlayer = true }
        }
        .task { await Session.shared.restore() }
        .task { await AudioCacheIndex.shared.load() }
        #if DEBUG
        .task { DebugScene.run(router: router, player: player) }
        #endif
        .tabBarMinimizeBehavior(.onScrollDown)
        // Nothing playing, nothing above the tab bar.
        .tabViewBottomAccessory(isEnabled: player.current != nil) {
            MiniPlayer(zoom: playerZoom)
        }
        // The full player grows out of the small one, and shrinks back into
        // it when pulled down.
        .fullScreenCover(isPresented: $router.showsPlayer) {
            NowPlayingView()
                .navigationTransition(.zoom(sourceID: MiniPlayer.transitionID, in: playerZoom))
        }
        .sheet(isPresented: $router.showsSettings) {
            SettingsView()
        }
        .sheet(isPresented: $router.showsLogin) {
            LoginView()
        }
        // While the player shows, it presents this sheet itself.
        .sheet(item: Binding(get: { router.showsPlayer ? nil : router.addToPlaylistTrack },
                             set: { router.addToPlaylistTrack = $0 })) { track in
            AddToPlaylistSheet(track: track)
        }
        .toasts()
    }
}

/// What went wrong or how something went, a few seconds at the top: the
/// player's errors, the router's toasts and the session's notices.
struct ToastOverlay: ViewModifier {
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @Environment(Session.self) private var session

    private var network: AppNetwork { .shared }
    private var message: String? { player.errorMessage ?? router.toast ?? session.notice ?? network.notice }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message {
                    ErrorToast(message: message) {
                        if player.errorMessage != nil {
                            player.errorMessage = nil
                        } else if router.toast != nil {
                            router.toast = nil
                        } else if session.notice != nil {
                            session.notice = nil
                        } else {
                            network.notice = nil
                        }
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.35), value: message)
    }
}

extension View {
    func toasts() -> some View { modifier(ToastOverlay()) }
}

struct ErrorToast: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .lineLimit(3)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 20)
            .onTapGesture(perform: dismiss)
            .task(id: message) {
                try? await Task.sleep(for: .seconds(4))
                dismiss()
            }
    }
}

struct SettingsView: View {
    @Environment(Player.self) private var player
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @AppStorage("region") private var region = Locale.current.region?.identifier ?? "US"
    @AppStorage(Regions.chartsKey) private var chartCountries = ""
    @AppStorage(HomeFilter.key) private var hidesIndianMusic = true
    @AppStorage(AudioCache.limitKey) private var cacheLimitMB = AudioCache.defaultLimitMB
    /// Bytes the songs, covers and lyrics kept take, once counted.
    @State private var cacheUsage: Int64?
    @State private var confirmsClear = false

    private var qualityNote: String {
        guard player.quality == .high else { return "所有人都能用的 AAC 128 kbps。" }
        guard session.isSignedIn else { return "256 kbps 需要登录 YouTube Premium 账号，未登录时用 128 kbps。" }
        let base = switch player.hasPremium {
        case true?: "这个账号有 Premium，播放 AAC 256 kbps。"
        case false?: "256 kbps 只给 YouTube Music Premium 或完整版 YouTube Premium，这个账号用 128 kbps。"
        case nil: "Premium 账号播放 AAC 256 kbps；没有 Premium 时自动用 128 kbps。"
        }
        guard let issue = player.lastPremiumIssue else { return base }
        return base + "\n最近一次没拿到 256k：\(issue)"
    }

    private var chartsSummary: String {
        Regions.charts(chartCountries, region: region).map(Regions.name).joined(separator: "、")
    }

    private var cacheSummary: String {
        let count = AudioCacheIndex.shared.entries.count
        guard let cacheUsage else { return "\(count) 首" }
        return "\(count) 首 · " + ByteCountFormatter.string(fromByteCount: cacheUsage, countStyle: .file)
    }

    private static func limitLabel(_ mb: Int) -> String {
        mb % 1024 == 0 ? "\(mb / 1024) GB" : "\(mb) MB"
    }

    private func countUsage() async {
        cacheUsage = await Task.detached(priority: .utility) {
            AudioCache.usage() + OfflineStore.usage(of: CoverStore.directory) + OfflineStore.usage(of: LyricsStore.directory)
        }.value
    }

    private var offlineNote: String {
        let base = "打开后只播放已缓存的歌，不使用任何流量。机上 Wi-Fi 没付费这类连着却上不了网的情况，App 会自动识别。"
        let network = AppNetwork.shared
        if network.manualOffline { return base }
        if !network.systemOnline { return base + "\n现在没有网络，只播放已缓存的歌。" }
        if network.unreachable { return base + "\n现在网络不通，只播放已缓存的歌；恢复后会自动切回。" }
        return base
    }

    var body: some View {
        @Bindable var player = player
        @Bindable var network = AppNetwork.shared
        NavigationStack {
            Form {
                Section {
                    Toggle("离线模式", isOn: $network.manualOffline)
                } footer: {
                    Text(offlineNote)
                }
                Section {
                    LabeledContent("已缓存", value: cacheSummary)
                    Picker("缓存上限", selection: $cacheLimitMB) {
                        ForEach(AudioCache.limitChoices, id: \.self) { Text(Self.limitLabel($0)).tag($0) }
                    }
                    Button("清空缓存", role: .destructive) { confirmsClear = true }
                        .disabled(AudioCacheIndex.shared.entries.isEmpty)
                } header: {
                    Text("离线缓存")
                } footer: {
                    Text("听过的歌会自动缓存，超过上限时先删最久没听的。缓存放在系统不会自动清理的位置，也不进 iCloud 备份。")
                }
                .onChange(of: cacheLimitMB) {
                    Task {
                        await Task.detached(priority: .utility) { AudioCache.trim() }.value
                        await countUsage()
                    }
                }
                .confirmationDialog("清空缓存？", isPresented: $confirmsClear, titleVisibility: .visible) {
                    Button("清空缓存", role: .destructive) {
                        AudioCacheIndex.shared.clear()
                        Task {
                            // The files go on their downloads' queues: counted once they have.
                            try? await Task.sleep(for: .milliseconds(500))
                            await countUsage()
                        }
                    }
                } message: {
                    Text("已缓存的歌曲、封面和歌词都会删除（正在播放的这首除外），没有网络时就听不了它们了。")
                }
                Section {
                    Picker("曲库地区", selection: $region) {
                        ForEach(Regions.catalogue, id: \.self) { Text(Regions.name($0)).tag($0) }
                        if !Regions.catalogue.contains(region) {
                            Text(Regions.name(region)).tag(region)
                        }
                    }
                    NavigationLink {
                        ChartCountriesView()
                    } label: {
                        LabeledContent("排行榜", value: chartsSummary)
                    }
                } footer: {
                    Text("首页推荐按曲库地区来，排行榜可以同时看几个地区。歌能不能播，看的是你联网时所在的地方。")
                }
                .onChange(of: region) {
                    NotificationCenter.default.post(name: .catalogChanged, object: nil)
                }
                Section {
                    Toggle("首页不推荐印度音乐", isOn: $hidesIndianMusic)
                } footer: {
                    Text("首页的推荐、流派和心情电台里不再出现。搜索和音乐库不受影响。")
                }
                .onChange(of: hidesIndianMusic) {
                    NotificationCenter.default.post(name: .catalogChanged, object: nil)
                }
                Section {
                    Picker("音质", selection: $player.quality) {
                        ForEach(AudioQuality.allCases) { Text($0.label).tag($0) }
                    }
                } footer: {
                    Text(qualityNote)
                }
                Section {
                    Toggle("音量均衡", isOn: $player.normalizeVolume)
                } footer: {
                    Text("按 YouTube 测得的响度，把偏响的歌调低到同一水平。")
                }
                Section {
                    Toggle("自动播放", isOn: $player.autoplay)
                } footer: {
                    Text("专辑、歌单播完后，接着播放和最后一首相似的歌。")
                }
                if session.isSignedIn {
                    Section {
                        Toggle("同步播放记录", isOn: $player.reportsPlays)
                    } footer: {
                        Text("把在这里听的歌记进 YouTube 账号的播放记录，推荐会更懂你。")
                    }
                }
                Section {
                    LabeledContent("歌词", value: "LRCLib · YouTube Music")
                    LabeledContent("许可证", value: "AGPL-3.0")
                    Link("源代码", destination: URL(string: "https://github.com/shaun17/YTBMusic")!)
                    // Why songs broke off or were passed over, to look into.
                    if FileManager.default.fileExists(atPath: Player.logURL.path) {
                        ShareLink("导出播放日志", item: Player.logURL)
                    }
                } footer: {
                    Text("本应用以 AGPL-3.0 开源，参考 ytb-music（AGPL-3.0）实现。256k 音轨的地址用 yt-dlp/ejs（Unlicense，内含 meriyah、astring）解出。本应用与 YouTube、Google 无关，音乐版权归各权利人所有。")
                }
            }
            .task { await countUsage() }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// The countries whose charts Home shows, a row each, in the order they
/// were ticked.
struct ChartCountriesView: View {
    @AppStorage(Regions.chartsKey) private var stored = ""
    @AppStorage("region") private var region = Locale.current.region?.identifier ?? "US"

    var body: some View {
        let chosen = Regions.charts(stored, region: region)
        List {
            Section {
                ForEach(Regions.chartChoices(region: region), id: \.self) { code in
                    Button {
                        stored = Regions.toggling(code, in: chosen).joined(separator: ",")
                    } label: {
                        HStack {
                            Text(Regions.name(code)).foregroundStyle(Color.primary)
                            Spacer()
                            if let i = chosen.firstIndex(of: code) {
                                // Its place on Home, when more than one.
                                if chosen.count > 1 { Text("\(i + 1)").foregroundStyle(.secondary) }
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                }
            } footer: {
                Text("首页每个勾选的地区一行排行榜，按勾选的先后排列。至少保留一个。")
            }
        }
        .navigationTitle("排行榜")
        .navigationBarTitleDisplayMode(.inline)
    }
}
