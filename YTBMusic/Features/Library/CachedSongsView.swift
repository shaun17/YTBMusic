import SwiftUI

/// The songs all on disk, the latest played first: what plays offline,
/// on a plane say. Found by name, played, shuffled, or taken out; or
/// grouped by style, credits or playback source.
struct CachedSongsView: View {
    enum Mode: String {
        // Keep the previous 分类 selection on the new genre page.
        case songs, genres = "sources", artists, albums, origins

        var prompt: String {
            switch self {
            case .songs: "搜索已缓存的歌"
            case .genres: "搜索曲风"
            case .artists: "搜索歌手"
            case .albums: "搜索专辑"
            case .origins: "搜索播放来源"
            }
        }
    }

    @AppStorage("cachedSongsMode") private var mode = Mode.songs
    @State private var query = ""

    private var index: AudioCacheIndex { .shared }
    private var network: AppNetwork { .shared }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    private var shownTracks: [Track] {
        let all = index.tracks
        let q = trimmedQuery
        guard !q.isEmpty else { return all }
        return all.filter { t in
            t.title.localizedStandardContains(q) || t.artistLine.localizedStandardContains(q)
                || (t.album?.name.localizedStandardContains(q) ?? false)
        }
    }

    private var shownGroups: [PlaySource.Group] {
        guard mode != .songs, mode != .genres else { return [] }
        let q = trimmedQuery
        return index.categories.groups.compactMap { group in
            switch group.kind {
            case .artist: guard mode == .artists else { return nil }
            case .album: guard mode == .albums else { return nil }
            case .playlist, .radio, .channel: guard mode == .origins else { return nil }
            }
            guard !q.isEmpty else { return group }
            let matches = group.sources.filter { $0.source.title.localizedStandardContains(q) }
            return matches.isEmpty ? nil : PlaySource.Group(kind: group.kind, sources: matches)
        }
    }

    var body: some View {
        @Bindable var network = network
        let tracks = mode == .songs ? shownTracks : []
        let groups = shownGroups
        let genres = mode == .genres ? index.genreGroups.filter {
            trimmedQuery.isEmpty || $0.genre.title.localizedStandardContains(trimmedQuery)
        } : []
        List {
            if !index.tracks.isEmpty {
                Picker("显示", selection: $mode) {
                    Text("歌曲").tag(Mode.songs)
                    Text("曲风").tag(Mode.genres)
                    Text("歌手").tag(Mode.artists)
                    Text("专辑").tag(Mode.albums)
                    Text("来源").tag(Mode.origins)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
            }
            switch mode {
            case .songs:
                CachedTrackSections(tracks: tracks, footer: index.tracks.isEmpty ? nil : footer)
            case .genres:
                Section {
                    ForEach(genres, id: \.genre) { item in
                        NavigationLink {
                            CachedGenreView(genre: item.genre)
                        } label: {
                            SourceRow(title: item.genre.title, count: item.tracks.count,
                                      symbol: "waveform", cover: item.tracks.first)
                        }
                        .contextMenu {
                            Button("播放", systemImage: "play.fill") { Player.shared.play(item.tracks) }
                            Button("随机播放", systemImage: "shuffle") { Player.shared.shuffle(item.tracks) }
                        }
                    }
                } footer: {
                    if trimmedQuery.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            if index.identifyingGenres {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Text("正在识别曲风…")
                                }
                            }
                            Text("长按歌曲可修改曲风。")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
            case .artists, .albums, .origins:
                ForEach(groups) { group in
                    Section {
                        ForEach(group.sources, id: \.source.id) { item in
                            NavigationLink {
                                CachedSourceView(source: item.source)
                            } label: {
                                SourceRow(title: item.source.title, count: item.count, symbol: group.kind.symbol,
                                          cover: item.tracks.first)
                            }
                        }
                    } header: {
                        if mode == .origins { Text(group.kind.heading) }
                    }
                }
                if groups.isEmpty, trimmedQuery.isEmpty, !index.tracks.isEmpty {
                    Text(mode == .origins ? "从流派电台、歌单或单曲电台播放后，来源会显示在这里。" : "缓存的歌曲暂时没有这项信息。")
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if index.tracks.isEmpty {
                ContentUnavailableView {
                    Label("还没有缓存的歌", systemImage: "arrow.down.circle")
                } description: {
                    Text(index.untitledCount > 0
                         ? "有 \(index.untitledCount) 首以前缓存的歌缺少歌曲信息，再次播放后会出现在这里。"
                         : "听过的歌会自动缓存在这里，没有网络时也能播放。")
                }
            } else if !trimmedQuery.isEmpty, tracks.isEmpty, groups.isEmpty, genres.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: mode.prompt)
        .onChange(of: mode) { query = "" }
        .onAppear { index.identifyGenres() }
        .navigationTitle("已缓存")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Toggle(isOn: $network.manualOffline) {
                    Label("离线模式", systemImage: "airplane")
                }
                .toggleStyle(.button)
            }
        }
    }

    private var footer: String {
        var parts = ["\(index.tracks.count) 首 · 占用 " + ByteCountFormatter.string(fromByteCount: index.totalBytes, countStyle: .file)]
        if index.untitledCount > 0 {
            parts.append("另有 \(index.untitledCount) 首缺少歌曲信息，再次播放后会显示在这里")
        }
        return parts.joined(separator: "。")
    }
}

private struct CachedGenreView: View {
    let genre: MusicGenre

    var body: some View {
        let index = AudioCacheIndex.shared
        CachedCollection(title: genre.title, tracks: index.tracks.filter { index.genre(for: $0.id) == genre })
    }
}

private struct CachedSourceView: View {
    let source: PlaySource

    var body: some View {
        CachedCollection(title: source.title, tracks: AudioCacheIndex.shared.categories.tracks(from: source))
    }
}

private struct CachedCollection: View {
    let title: String
    let tracks: [Track]

    var body: some View {
        List {
            CachedTrackSections(tracks: tracks, footer: tracks.isEmpty ? nil : "\(tracks.count) 首")
        }
        .listStyle(.plain)
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView("这里暂时没有歌曲", systemImage: "music.note")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Cached songs with their play and shuffle buttons, a row each, taken out
/// by a swipe (the one playing excepted).
private struct CachedTrackSections: View {
    let tracks: [Track]
    let footer: String?

    @Environment(Player.self) private var player

    var body: some View {
        if !tracks.isEmpty {
            Section {
                HStack(spacing: 12) {
                    Button { player.play(tracks) } label: {
                        Label("播放", systemImage: "play.fill").frame(maxWidth: .infinity)
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { player.shuffle(tracks) } label: {
                        Label("随机播放", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .listRowSeparator(.hidden)
            }
        }
        Section {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                TrackRow(track: t, remove: player.current?.id == t.id ? nil : { AudioCacheIndex.shared.remove(t.id) }) {
                    player.play(tracks, at: i)
                }
            }
        } footer: {
            if let footer { Text(footer) }
        }
    }
}

/// A source of cached songs: its latest song's cover, or its kind's
/// symbol, its name and how many songs it gave.
private struct SourceRow: View {
    let title: String
    let count: Int
    let symbol: String
    let cover: Track?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let url = cover?.artwork(120) {
                    ArtworkView(url: url, cornerRadius: 5)
                } else {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary, in: .rect(cornerRadius: 5))
                }
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                Text("\(count) 首").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
