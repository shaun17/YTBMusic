import SwiftUI

/// A song in a list: its cover (or its number on an album), name and
/// credits, and a menu of what to do with it.
struct TrackRow: View {
    enum Leading { case artwork, number(Int) }

    let track: Track
    var leading: Leading = .artwork
    var showsDuration = true
    /// Takes the song out of somewhere (the cache): offered on a swipe.
    var remove: (() -> Void)? = nil
    let action: () -> Void

    @Environment(Player.self) private var player

    private var isCurrent: Bool { player.current?.id == track.id }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                leadingView
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.body)
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if track.isVideo {
                            Image(systemName: "play.rectangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if showsDuration, let d = track.duration {
                    Text(formatTime(d))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
            // Offline, what isn't cached shows as what won't play.
            .opacity(player.canPlay(track) ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!player.canPlay(track))
        .contextMenu { TrackMenu(track: track) }
        .swipeActions(edge: .leading) {
            Button("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }
                .tint(.indigo)
        }
        .swipeActions(edge: .trailing) {
            if let remove {
                Button("删除", systemImage: "trash", role: .destructive, action: remove)
            }
            Button("加入队列", systemImage: "text.append") { player.enqueue(track) }
                .tint(.orange)
        }
    }

    private var subtitle: String {
        switch leading {
        case .number: track.artistLine
        case .artwork: track.subtitle
        }
    }

    @ViewBuilder private var leadingView: some View {
        switch leading {
        case .artwork:
            ArtworkView(url: track.artwork(120), cornerRadius: 5)
                .frame(width: 48, height: 48)
                .overlay {
                    if isCurrent { NowPlayingBadge().background(.black.opacity(0.35), in: .rect(cornerRadius: 5)) }
                }
        case .number(let n):
            Group {
                if isCurrent {
                    NowPlayingBadge()
                } else {
                    Text("\(n)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28)
        }
    }
}

/// The bars that mark the song playing.
struct NowPlayingBadge: View {
    @Environment(Player.self) private var player

    var body: some View {
        Image(systemName: "waveform")
            .font(.callout.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What can be done with a song, wherever it shows.
struct TrackMenu: View {
    let track: Track

    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @Environment(Session.self) private var session

    var body: some View {
        if session.isSignedIn {
            let liked = session.isLiked(track)
            Button(liked ? "取消喜欢" : "喜欢", systemImage: liked ? "heart.slash" : "heart") { session.toggleLike(track) }
            Button("添加到歌单…", systemImage: "text.badge.plus") { router.addToPlaylistTrack = track }
            Divider()
        }
        Button("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(track) }
        Button("加入播放队列", systemImage: "text.append") { player.enqueue(track) }
        Button("开始电台", systemImage: "dot.radiowaves.left.and.right") { player.startRadio(from: track) }
        if AudioCacheIndex.shared.isCached(track.id) {
            GenreMenu(trackID: track.id)
        }
        Divider()
        if let artist = track.artists.first(where: { $0.id != nil }), let id = artist.id {
            Button("前往歌手：\(artist.name)", systemImage: "music.microphone") { router.open(.artist(id)) }
        }
        if let album = track.album, let id = album.id {
            Button("前往专辑", systemImage: "square.stack") { router.open(.album(id)) }
        }
        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(track.id)")!) {
            Label("分享", systemImage: "square.and.arrow.up")
        }
    }
}

private struct GenreMenu: View {
    let trackID: String

    var body: some View {
        let index = AudioCacheIndex.shared
        let selection = Binding<MusicGenre?>(
            get: { index.genres.correction(for: trackID) },
            set: { genre in
                index.genres.set(genre, for: trackID)
                if genre == nil { index.identifyGenres() }
            }
        )
        Menu("曲风 · \(index.genre(for: trackID).title)", systemImage: "waveform") {
            Picker("曲风", selection: selection) {
                Text("自动识别").tag(nil as MusicGenre?)
                ForEach(MusicGenre.allCases, id: \.self) { genre in
                    Text(genre.title).tag(Optional(genre))
                }
            }
            .pickerStyle(.inline)
        }
    }
}

func formatTime(_ t: TimeInterval) -> String {
    guard t.isFinite, t >= 0 else { return "0:00" }
    let s = Int(t.rounded(.down))
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}
