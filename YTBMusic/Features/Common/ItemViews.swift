import SwiftUI

/// Any item in a list: songs play, the rest open their page.
struct ItemRow: View {
    let item: MusicItem
    /// What tapping a song does.
    let onTrack: (Track) -> Void

    var body: some View {
        switch item {
        case .track(let t):
            TrackRow(track: t) { onTrack(t) }
        default:
            NavigationLink(value: Route(item)) {
                HStack(spacing: 12) {
                    ArtworkView(url: Artwork.url(item.thumbnail, size: 120), cornerRadius: 5, circle: isArtist)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).lineLimit(1)
                        Text(kindLabel)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private var isArtist: Bool {
        if case .artist = item { true } else { false }
    }

    private var kindLabel: String {
        switch item {
        case .album(let a): a.subtitle
        case .artist(let a): ["歌手", a.subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .playlist(let p): p.subtitle ?? p.author ?? "歌单"
        case .track: ""
        }
    }
}

/// An item in a carousel: a cover over its name.
struct ItemCard: View {
    let item: MusicItem
    let onTrack: (Track) -> Void

    static let width: CGFloat = 148

    var body: some View {
        switch item {
        case .track(let t):
            Button { onTrack(t) } label: { card }
                .buttonStyle(.plain)
                .contextMenu { TrackMenu(track: t) }
        default:
            NavigationLink(value: Route(item)) { card }
                .buttonStyle(.plain)
        }
    }

    private var isArtist: Bool {
        if case .artist = item { true } else { false }
    }

    private var isVideo: Bool {
        if case .track(let t) = item { t.isVideo } else { false }
    }

    private var card: some View {
        VStack(alignment: isArtist ? .center : .leading, spacing: 6) {
            ArtworkView(url: Artwork.url(item.thumbnail, size: 400), cornerRadius: 8, circle: isArtist)
                .frame(width: isVideo ? Self.width * 16 / 9 : Self.width, height: Self.width)
            Text(item.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(isArtist ? 1 : 2, reservesSpace: !isArtist)
                .multilineTextAlignment(isArtist ? .center : .leading)
            if !item.subtitle.isEmpty, !isArtist {
                Text(item.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: isVideo ? Self.width * 16 / 9 : Self.width, alignment: isArtist ? .center : .leading)
        .contentShape(Rectangle())
    }
}

/// A shelf of a page: songs a row each, paged sideways four to a column,
/// or cards in a row.
struct ShelfView: View {
    let shelf: Shelf

    @Environment(Player.self) private var player

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !shelf.title.isEmpty {
                HStack {
                    Text(shelf.title).font(.title3.bold())
                    Spacer()
                    if shelf.style == .rows, !shelf.tracks.isEmpty {
                        Button("全部播放") { player.play(shelf.tracks) }
                            .font(.subheadline)
                    }
                }
                .padding(.horizontal)
            }
            switch shelf.style {
            case .rows: rows
            case .cards: cards
            }
        }
    }

    private var rows: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHGrid(rows: Array(repeating: GridItem(.fixed(56), spacing: 4), count: min(4, shelf.items.count)), spacing: 16) {
                ForEach(shelf.items) { item in
                    ItemRow(item: item, onTrack: play)
                        .containerRelativeFrame(.horizontal) { w, _ in w * 0.86 }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    private var cards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(shelf.items) { item in
                    ItemCard(item: item, onTrack: play)
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    private func play(_ t: Track) {
        let tracks = shelf.tracks
        if tracks.count > 1, let i = tracks.firstIndex(of: t) {
            player.play(tracks, at: i)
        } else {
            player.startRadio(from: t)
        }
    }
}

/// Loading, failed, or nothing there: what a page shows instead of itself.
struct LoadStateView: View {
    let error: Error?
    let retry: () async -> Void

    var body: some View {
        if let error {
            ContentUnavailableView {
                Label("加载失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error.localizedDescription)
            } actions: {
                Button("重试") { Task { await retry() } }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
