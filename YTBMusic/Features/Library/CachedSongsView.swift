import SwiftUI

/// The songs all on disk, the latest played first: what plays offline,
/// on a plane say. Found by name, played, shuffled, or taken out; or
/// sorted by what they were played from, a kind of music each.
struct CachedSongsView: View {
    enum Mode: String {
        case songs, sources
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
        let q = trimmedQuery
        guard !q.isEmpty else { return index.sourceGroups }
        return index.sourceGroups.compactMap { group in
            var g = group
            g.sources = group.sources.filter { $0.source.title.localizedStandardContains(q) }
            return g.sources.isEmpty ? nil : g
        }
    }

    var body: some View {
        @Bindable var network = network
        let tracks = shownTracks
        let groups = shownGroups
        let unsorted = trimmedQuery.isEmpty ? index.tracks(from: nil).count : 0
        List {
            if !index.tracks.isEmpty {
                Picker("显示", selection: $mode) {
                    Text("歌曲").tag(Mode.songs)
                    Text("分类").tag(Mode.sources)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
            }
            switch mode {
            case .songs:
                CachedTrackSections(tracks: tracks, footer: index.tracks.isEmpty ? nil : footer)
            case .sources:
                ForEach(groups) { group in
                    Section(group.kind.heading) {
                        ForEach(group.sources, id: \.source.id) { item in
                            NavigationLink {
                                CachedSourceView(source: item.source)
                            } label: {
                                SourceRow(title: item.source.title, count: item.count, symbol: group.kind.symbol,
                                          cover: index.tracks(from: item.source).first)
                            }
                        }
                    }
                }
                if unsorted > 0 {
                    Section {
                        NavigationLink {
                            CachedSourceView(source: nil)
                        } label: {
                            SourceRow(title: "未分类", count: unsorted, symbol: "tray", cover: nil)
                        }
                    } footer: {
                        Text("缓存时还没记下来源的歌。从电台、歌单、专辑或歌手页再播放一次，就会归到对应的分类。")
                    }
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
            } else if !trimmedQuery.isEmpty, mode == .songs ? tracks.isEmpty : groups.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: mode == .songs ? "搜索已缓存的歌" : "搜索分类")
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

/// The cached songs played from one source, or from none: played,
/// shuffled or taken out, offline too.
struct CachedSourceView: View {
    let source: PlaySource?

    var body: some View {
        let tracks = AudioCacheIndex.shared.tracks(from: source)
        List {
            CachedTrackSections(tracks: tracks, footer: tracks.isEmpty ? nil : "\(tracks.count) 首")
        }
        .listStyle(.plain)
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView("这里的歌都已删除", systemImage: "music.note")
            }
        }
        .navigationTitle(source?.title ?? "未分类")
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
