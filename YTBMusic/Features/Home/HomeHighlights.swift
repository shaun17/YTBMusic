import SwiftUI

/// Today's date as the page words it: "12月7日 星期一".
private func today() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "M月d日 EEEE"
    return f.string(from: .now)
}

/// Who sings the first few of the songs, and how many there are.
private func artistsLine(_ tracks: [Track]) -> String {
    var names: [String] = []
    for t in tracks {
        for a in t.artists where !a.name.isEmpty && !names.contains(a.name) {
            names.append(a.name)
        }
        if names.count >= 3 { break }
    }
    let lead = names.prefix(3).joined(separator: "、")
    return lead.isEmpty ? "\(tracks.count) 首" : "\(lead) 等 \(tracks.count) 首"
}

// MARK: - Quick picks

/// The songs the home page leads with, on their first cover's colors, its
/// cover and the next two fanned at the side. Tap for the list; the button
/// plays them all.
struct QuickPicksCard: View {
    let tracks: [Track]

    @Environment(Player.self) private var player

    var body: some View {
        NavigationLink(value: Route.quickPicks(tracks)) {
            ZStack(alignment: .topLeading) {
                backdrop
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(today())
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                        Text("快速精选")
                            .font(.system(size: 30, weight: .heavy))
                            .tracking(-0.5)
                        Text(artistsLine(tracks))
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(2)
                    }
                    Spacer(minLength: 12)
                    covers
                }
                .padding(20)
            }
            .foregroundStyle(.white)
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        // Over the card, not in it: its tap plays rather than opens.
        .overlay(alignment: .bottomLeading) {
            Button {
                player.play(tracks)
            } label: {
                Label("播放", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(.white, in: Capsule())
                    .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
            .padding(20)
        }
        .padding(.horizontal)
    }

    /// The first cover, blurred into the card's colors, darker where the
    /// words go.
    private var backdrop: some View {
        ZStack {
            Color(white: 0.25)
            ArtworkView(url: tracks.first?.artwork(200), cornerRadius: 0)
                .scaleEffect(1.8)
                .blur(radius: 40)
            LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.15)], startPoint: .leading, endPoint: .trailing)
        }
    }

    private var covers: some View {
        ZStack {
            ForEach(Array(tracks.prefix(3).enumerated().reversed()), id: \.offset) { i, t in
                ArtworkView(url: t.artwork(400), cornerRadius: 8)
                    .frame(width: 104, height: 104)
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                    .scaleEffect(1 - CGFloat(i) * 0.08)
                    .rotationEffect(.degrees(Double(i) * -7), anchor: .bottom)
                    .offset(x: CGFloat(i) * -18)
            }
        }
        .frame(width: 140, alignment: .trailing)
        .padding(.top, 4)
    }
}

/// The quick picks a row each, to play from any of them.
struct QuickPicksView: View {
    let tracks: [Track]

    @Environment(Player.self) private var player

    var body: some View {
        List {
            DetailHeader(
                artwork: tracks.first?.artwork(600),
                title: "快速精选",
                subtitle: "\(today()) · \(artistsLine(tracks))",
                description: nil,
                canPlay: !tracks.isEmpty,
                play: { player.play(tracks) },
                shuffle: { player.shuffle(tracks) }
            ) {
                EmptyView()
            }
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())

            ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                TrackRow(track: t) { player.play(tracks, at: i) }
            }
        }
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Charts

/// The region's charts, two to a column, paged sideways; each opens as a
/// playlist.
struct ChartsShelf: View {
    let model: HomeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("排行榜")
                .font(.title3.bold())
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(ChartCard.height), spacing: 14), count: min(2, model.charts.count)), spacing: 16) {
                    ForEach(model.charts) { chart in
                        ChartCard(chart: chart, top: model.chartTops[chart.id])
                            .containerRelativeFrame(.horizontal) { w, _ in w * 0.86 }
                            .task { await model.loadTop(of: chart) }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

/// A chart: its cover, its name, and its first three songs.
struct ChartCard: View {
    let chart: PlaylistItem
    /// Nil while they come.
    let top: [Track]?

    static let height: CGFloat = 88

    var body: some View {
        NavigationLink(value: Route.playlist(chart.id)) {
            HStack(spacing: 12) {
                ArtworkView(url: Artwork.url(chart.thumbnail, size: 240), cornerRadius: 6)
                    .frame(width: Self.height, height: Self.height)
                VStack(alignment: .leading, spacing: 4) {
                    Text(chart.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let top, top.isEmpty {
                        Text(chart.subtitle ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else {
                        ForEach(0..<3, id: \.self) { i in
                            line(i, top?[safe: i])
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A placeholder until the song comes.
    private func line(_ i: Int, _ t: Track?) -> some View {
        HStack(spacing: 8) {
            Text("\(i + 1)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 10, alignment: .leading)
            if let t {
                Text("\(Text(t.title).fontWeight(.medium))  \(Text(t.artistLine).foregroundStyle(.secondary))")
                    .font(.caption)
                    .lineLimit(1)
            } else {
                Text("一首排行榜上的歌 · 歌手")
                    .font(.caption)
                    .redacted(reason: .placeholder)
            }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
