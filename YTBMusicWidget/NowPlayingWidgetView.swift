import AppIntents
import SwiftUI
import WidgetKit

struct NowPlayingWidgetView: View {
    let entry: NowPlayingEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let song = entry.state.song {
                switch family {
                case .systemSmall: SmallPlayer(entry: entry, song: song)
                case .systemLarge: LargePlayer(entry: entry, song: song)
                default: MediumPlayer(entry: entry, song: song)
                }
            } else {
                NothingPlaying()
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) {
            Backdrop(cover: entry.state.song.flatMap(entry.cover))
        }
        .widgetURL(WidgetState.playerURL)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: Sizes

/// The cover and the button that matters, over the title.
private struct SmallPlayer: View {
    let entry: NowPlayingEntry
    let song: WidgetState.Song

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Cover(image: entry.cover(song), cornerRadius: 10)
                    .frame(maxWidth: 76, maxHeight: 76, alignment: .topLeading)
                Spacer(minLength: 8)
                PlayButton(isPlaying: entry.state.isPlaying, size: 44)
            }
            Spacer(minLength: 8)
            SongTitle(song: song)
            SongProgress(state: entry.state)
                .padding(.top, 8)
        }
    }
}

private struct MediumPlayer: View {
    let entry: NowPlayingEntry
    let song: WidgetState.Song

    var body: some View {
        HStack(spacing: 16) {
            Cover(image: entry.cover(song), cornerRadius: 12)
            VStack(alignment: .leading, spacing: 0) {
                SongTitle(song: song)
                Spacer(minLength: 6)
                SongProgress(state: entry.state, showsTimes: true)
                Spacer(minLength: 2)
                Transport(state: entry.state)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// The medium one, with the songs coming up under it.
private struct LargePlayer: View {
    let entry: NowPlayingEntry
    let song: WidgetState.Song

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MediumPlayer(entry: entry, song: song)
                .frame(height: 120)
            if entry.state.upcoming.isEmpty {
                Text("后面还没有歌")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // As many as there is room for, on the smaller phones.
                ViewThatFits(in: .vertical) {
                    ForEach((1...entry.state.upcoming.count).reversed(), id: \.self) { count in
                        list(entry.state.upcoming.prefix(count))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func list(_ songs: ArraySlice<WidgetState.Song>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("接下来")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.6))
            // By place: a queue may have a song twice.
            ForEach(Array(songs.enumerated()), id: \.offset) { _, next in
                Button(intent: PlayUpcomingIntent(songID: next.id)) {
                    HStack(spacing: 10) {
                        Cover(image: entry.cover(next), cornerRadius: 6)
                            .frame(width: 36, height: 36)
                        SongTitle(song: next, isSmall: true)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct NothingPlaying: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.6))
            Text("还没有在放的歌")
                .font(.subheadline.weight(.medium))
            Text("点开 App 挑一首")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Parts

private struct SongTitle: View {
    let song: WidgetState.Song
    var isSmall = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(song.title)
                .font(isSmall ? .footnote.weight(.medium) : .subheadline.weight(.semibold))
            if !song.artist.isEmpty {
                Text(song.artist)
                    .font(isSmall ? .caption2 : .caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .lineLimit(1)
    }
}

/// How far the song is. Playing, it runs on by the clock, without the
/// widget being drawn again.
private struct SongProgress: View {
    let state: WidgetState
    var showsTimes = false

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let span = state.span {
                    ProgressView(timerInterval: span, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                } else {
                    ProgressView(value: min(max(state.position, 0), length), total: length)
                }
            }
            .progressViewStyle(.linear)
            .tint(.white)
            if showsTimes {
                HStack {
                    if let span = state.span {
                        Text(timerInterval: span, countsDown: false)
                        Spacer(minLength: 0)
                        Text(timerInterval: span, countsDown: true)
                            .multilineTextAlignment(.trailing)
                    } else {
                        Text(Self.time(state.position))
                        Spacer(minLength: 0)
                        Text(state.duration > 0 ? Self.time(state.duration - state.position) : "")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private var length: TimeInterval { max(state.duration, 1) }

    /// As the running times are written: 3:05.
    private static func time(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct Transport: View {
    let state: WidgetState

    var body: some View {
        HStack(spacing: 0) {
            Button(intent: PreviousSongIntent()) { symbol("backward.fill") }
                .accessibilityLabel("上一首")
            Spacer(minLength: 0)
            PlayButton(isPlaying: state.isPlaying, size: 44)
            Spacer(minLength: 0)
            Button(intent: NextSongIntent()) { symbol("forward.fill") }
                .accessibilityLabel("下一首")
                .disabled(!state.hasNext)
                .opacity(state.hasNext ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.title3)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// A toggle rather than a button: the system turns it over the moment it is
/// tapped, before the app has answered, which takes a second when it has to
/// be launched. It turns over at once, too, not fading from one to the other.
private struct PlayButton: View {
    let isPlaying: Bool
    let size: CGFloat

    var body: some View {
        Toggle(isOn: isPlaying, intent: SetPlayingIntent(play: !isPlaying)) { EmptyView() }
            .toggleStyle(Style(size: size))
    }

    private struct Style: ToggleStyle {
        let size: CGFloat

        func makeBody(configuration: Configuration) -> some View {
            Image(systemName: configuration.isOn ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.45))
                .frame(width: size, height: size)
                .background(.white.opacity(0.18), in: .circle)
                .contentShape(Circle())
                .contentTransition(.identity)
                .transaction { $0.animation = nil }
                .accessibilityLabel(configuration.isOn ? "暂停" : "播放")
        }
    }
}

private struct Cover: View {
    let image: UIImage?
    let cornerRadius: CGFloat

    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.12))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    // In its own colours on a tinted home screen too.
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.fullColor)
                        .scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// The cover, blurred and darkened, as behind the app's own player.
private struct Backdrop: View {
    let cover: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if let cover {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(1.6)
                    .blur(radius: 50)
                    .opacity(0.9)
            } else {
                Color(white: 0.2)
            }
            Color.black.opacity(0.38)
        }
    }
}
