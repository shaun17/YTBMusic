import AVKit
import SwiftUI

struct NowPlayingView: View {
    enum Panel { case artwork, lyrics, queue }

    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var panel: Panel = .artwork
    @State private var scrub: Double?
    @State private var lyrics: Lyrics?
    @State private var lyricsLoading = false
    @Namespace private var hero

    /// The one spring every change of panel moves on.
    private static let panelSpring = Animation.spring(duration: 0.5, bounce: 0.12)

    var body: some View {
        ZStack {
            backdrop
            VStack(spacing: 0) {
                topBar
                stage
                if panel == .artwork {
                    titleBlock.transition(.opacity)
                }
                progress
                controls
                bottomBar
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .task(id: player.current.map { $0.id + "|" + $0.title }) { await loadLyrics() }
        .onAppear {
            panel = router.playerPanel
            router.playerPanel = .artwork
        }
        .animation(Self.panelSpring, value: player.current?.id)
        #if DEBUG
        .task {
            // `-flip`: back and forth between cover and lyrics, to watch the move.
            guard ProcessInfo.processInfo.arguments.contains("-flip") else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                show(panel == .artwork ? .lyrics : .artwork)
            }
        }
        #endif
        .sheet(item: Binding(get: { router.addToPlaylistTrack }, set: { router.addToPlaylistTrack = $0 })) { track in
            AddToPlaylistSheet(track: track)
                .environment(\.colorScheme, .light)
        }
        .toasts()
        .onChange(of: player.current == nil) { _, gone in if gone { dismiss() } }
    }

    // MARK: Parts

    private var backdrop: some View {
        ZStack {
            Color.black
            ArtworkView(url: player.current?.artwork(200), cornerRadius: 0)
                .scaleEffect(1.6)
                .blur(radius: 70)
                .opacity(0.9)
            Color.black.opacity(0.38)
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            VStack(spacing: 1) {
                Text(player.playingStation?.label ?? "正在播放")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.6))
                if let station = player.playingStation {
                    Text(station.name).font(.footnote.weight(.medium)).lineLimit(1)
                }
            }
            Spacer()
            if let t = player.current {
                Menu {
                    TrackMenu(track: t)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
    }

    private func show(_ p: Panel) {
        withAnimation(Self.panelSpring) { panel = p }
    }

    /// How tall the header is over the lyrics and the queue.
    private static let headerHeight: CGFloat = 76
    private static let smallCover: CGFloat = 56

    /// The cover and what shows beside or below it. The cover is one view
    /// throughout: from large in the middle to small in the header it only
    /// changes size, place and corners, so it moves as one picture.
    private var stage: some View {
        GeometryReader { geo in
            let large = max(0, min(geo.size.width, geo.size.height - 32))
            let small = Self.smallCover
            let big = panel == .artwork
            ZStack(alignment: .topLeading) {
                if !big {
                    VStack(spacing: 0) {
                        compactTitle
                            .frame(height: Self.headerHeight)
                        Group {
                            if panel == .lyrics {
                                LyricsPanel(lyrics: lyrics, loading: lyricsLoading)
                            } else {
                                QueuePanel()
                            }
                        }
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 28)),
                            removal: .opacity
                        ))
                    }
                    .transition(.opacity)
                }
                ArtworkView(url: player.current?.artwork(900), cornerRadius: big ? 12 : 8)
                    .frame(width: big ? large : small, height: big ? large : small)
                    .shadow(color: .black.opacity(big ? 0.35 : 0.2), radius: big ? 24 : 8, y: big ? 12 : 4)
                    .scaleEffect(big && !player.isPlaying ? 0.86 : 1)
                    .animation(.spring(duration: 0.45, bounce: 0.25), value: player.isPlaying)
                    .position(
                        x: big ? geo.size.width / 2 : small / 2,
                        y: big ? geo.size.height / 2 : Self.headerHeight / 2
                    )
                    .onTapGesture { show(big ? .lyrics : .artwork) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var titleBlock: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(player.current?.title ?? "")
                    .font(.title2.bold())
                    .lineLimit(1)
                artistButton
                    .font(.title3)
            }
            .matchedGeometryEffect(id: "title", in: hero, properties: .position, anchor: .leading)
            Spacer()
            likeButton(size: .title2)
        }
        .padding(.bottom, 18)
    }

    /// The title beside the small cover, in the header.
    private var compactTitle: some View {
        HStack(spacing: 12) {
            Color.clear.frame(width: Self.smallCover)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "").font(.headline).lineLimit(1)
                artistButton.font(.subheadline)
            }
            .matchedGeometryEffect(id: "title", in: hero, properties: .position, anchor: .leading)
            Spacer()
            likeButton(size: .title3)
        }
    }

    @ViewBuilder private func likeButton(size: Font) -> some View {
        if session.isSignedIn, let t = player.current {
            let liked = session.isLiked(t)
            Button { session.toggleLike(t) } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(size)
                    .foregroundStyle(liked ? Color.accentColor : .white.opacity(0.8))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: liked)
            .matchedGeometryEffect(id: "like", in: hero)
        }
    }

    private var artistButton: some View {
        Button {
            if let id = player.current?.artists.first(where: { $0.id != nil })?.id {
                router.open(.artist(id))
            }
        } label: {
            Text(player.current?.artistLine ?? "")
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    private var progress: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(get: { scrub ?? player.position }, set: { scrub = $0 }),
                in: 0...max(player.duration, 1)
            ) { editing in
                if editing {
                    player.scrubbing(true)
                } else {
                    if let scrub { player.seek(to: scrub) }
                    scrub = nil
                    player.scrubbing(false)
                }
            }
            .tint(.white)
            HStack {
                Text(formatTime(scrub ?? player.position))
                Spacer()
                if let hq = player.playingHQ {
                    let issue = hq ? nil : player.premiumIssue
                    HStack(spacing: 3) {
                        Text(hq ? "AAC 256k" : "AAC 128k")
                        // 256 was asked for: tap to see why it isn't.
                        if issue != nil { Image(systemName: "info.circle") }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(hq ? 0.85 : 0.5))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(.white.opacity(hq ? 0.6 : 0.3), lineWidth: 1))
                    .contentShape(Capsule())
                    .onTapGesture { if let issue { router.toast = "这首是 128k：\(issue)" } }
                }
                Spacer()
                Text("-" + formatTime(max(0, player.duration - (scrub ?? player.position))))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var controls: some View {
        HStack {
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 30))
            }
            Spacer()
            Button { player.toggle() } label: {
                ZStack {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 50))
                        .contentTransition(.symbolEffect(.replace))
                    if player.isBuffering && player.isPlaying {
                        ProgressView().tint(.white).offset(y: 44)
                    }
                }
                .frame(width: 80, height: 80)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 30))
            }
            .disabled(!player.hasNext)
            .opacity(player.hasNext ? 1 : 0.4)
            Spacer()
        }
        .buttonStyle(.plain)
        .padding(.vertical, 14)
    }

    private var bottomBar: some View {
        HStack {
            panelButton(.lyrics, icon: "quote.bubble")
            Spacer()
            RoutePicker().frame(width: 44, height: 44)
            Spacer()
            Button {
                player.repeatMode = player.repeatMode.next
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? .white.opacity(0.6) : .white)
                    .frame(width: 44, height: 44)
                    .background(player.repeatMode == .off ? Color.clear : .white.opacity(0.18), in: .rect(cornerRadius: 8))
            }
            Spacer()
            panelButton(.queue, icon: "list.bullet")
        }
        .buttonStyle(.plain)
    }

    private func panelButton(_ p: Panel, icon: String) -> some View {
        Button {
            show(panel == p ? .artwork : p)
        } label: {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(panel == p ? .white : .white.opacity(0.6))
                .frame(width: 44, height: 44)
                .background(panel == p ? .white.opacity(0.18) : Color.clear, in: .rect(cornerRadius: 8))
        }
    }

    // MARK: Lyrics

    private func loadLyrics() async {
        guard let track = player.current else { return }
        let offline = AppNetwork.shared.isOffline
        if let kept = LyricsStore.shared.lyrics(for: track, offline: offline) {
            lyrics = kept
            lyricsLoading = false
            return
        }
        lyrics = nil
        // Offline, none are asked for: the panel says why there are none.
        guard !offline else {
            lyricsLoading = false
            return
        }
        lyricsLoading = true
        let found = await LyricsService.lyrics(for: track)
        guard player.current?.id == track.id else { return }
        lyrics = found
        lyricsLoading = false
        if let found { LyricsStore.shared.keep(found, for: track) }
    }
}

// MARK: - Lyrics

struct LyricsPanel: View {
    let lyrics: Lyrics?
    let loading: Bool

    @Environment(Player.self) private var player
    /// When the lyrics were last scrolled by hand: following the song
    /// waits a little after, rather than pulling them from under a finger.
    @State private var touchedAt: Date?

    var body: some View {
        if loading {
            ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let lyrics {
            let current = lyrics.index(at: player.position)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: lyrics.synced ? 22 : 10) {
                        ForEach(lyrics.lines) { line in
                            Text(line.text.isEmpty && lyrics.synced ? "♪" : line.text)
                                .font(lyrics.synced ? .title2.weight(.bold) : .body.weight(.medium))
                                .foregroundStyle(.white.opacity(opacity(line, current: current, synced: lyrics.synced)))
                                .scaleEffect(lyrics.synced && line.id != current ? 0.94 : 1, anchor: .leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let t = line.time { player.seek(to: t) }
                                }
                                .id(line.id)
                        }
                        Text("歌词来源：\(lyrics.source)")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.4))
                            .padding(.top, 12)
                    }
                    .padding(.vertical, 140)
                    .animation(.spring(duration: 0.45, bounce: 0.1), value: current)
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting || phase == .decelerating { touchedAt = .now }
                }
                .onChange(of: current) { _, i in
                    guard let i else { return }
                    if let touchedAt, Date().timeIntervalSince(touchedAt) < 3 { return }
                    withAnimation(.spring(duration: 0.6, bounce: 0.05)) { proxy.scrollTo(i, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
                .onAppear {
                    if let current { proxy.scrollTo(current, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
            }
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.08),
                    .init(color: .black, location: 0.88),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        } else {
            ContentUnavailableView("暂无歌词", systemImage: "text.quote", description: Text(AppNetwork.shared.isOffline
                ? "离线时只能看到以前看过的歌词"
                : "LRCLib 和 YouTube Music 都没有这首歌的歌词"))
        }
    }

    private func opacity(_ line: LyricLine, current: Int?, synced: Bool) -> Double {
        guard synced else { return 0.85 }
        guard let current else { return 0.4 }
        return line.id == current ? 1 : 0.35
    }
}

// MARK: - Queue

struct QueuePanel: View {
    @Environment(Player.self) private var player

    var body: some View {
        List {
            Section {
                ForEach(Array(player.upcoming.enumerated()), id: \.offset) { offset, t in
                    Button {
                        player.jump(to: player.index + 1 + offset)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: t.artwork(120), cornerRadius: 4).frame(width: 42, height: 42)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.title).lineLimit(1)
                                Text(t.artistLine).font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .opacity(player.canPlay(t) ? 1 : 0.4)
                    }
                    .buttonStyle(.plain)
                    .disabled(!player.canPlay(t))
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(.white.opacity(0.12))
                }
                .onMove { player.moveUpcoming(from: $0, to: $1) }
                .onDelete { player.removeUpcoming(at: $0) }
            } header: {
                HStack {
                    Text(player.station.map { "接下来 · \($0.label)" } ?? "接下来")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Spacer()
                    Button("打乱", systemImage: "shuffle") { player.shuffleUpcoming() }
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                        .labelStyle(.iconOnly)
                        .disabled(player.upcoming.count < 2)
                }
                .textCase(nil)
            }
            if player.upcoming.isEmpty {
                Text("队列里没有更多歌曲")
                    .foregroundStyle(.white.opacity(0.5))
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}

// MARK: - AirPlay

struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.6)
        v.activeTintColor = .white
        v.prioritizesVideoDevices = false
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
