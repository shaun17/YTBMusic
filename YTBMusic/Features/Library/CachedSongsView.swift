import SwiftUI

/// The songs all on disk, the latest played first: what plays offline,
/// on a plane say. Found by name, played, shuffled, or taken out.
struct CachedSongsView: View {
    @Environment(Player.self) private var player
    @State private var query = ""

    private var index: AudioCacheIndex { .shared }
    private var network: AppNetwork { .shared }

    private var shown: [Track] {
        let all = index.tracks
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { t in
            t.title.localizedStandardContains(q) || t.artistLine.localizedStandardContains(q)
                || (t.album?.name.localizedStandardContains(q) ?? false)
        }
    }

    var body: some View {
        @Bindable var network = network
        let tracks = shown
        List {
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
                    TrackRow(track: t, remove: player.current?.id == t.id ? nil : { index.remove(t.id) }) {
                        player.play(tracks, at: i)
                    }
                }
            } footer: {
                if !index.tracks.isEmpty { Text(footer) }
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
            } else if tracks.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "搜索已缓存的歌")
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
