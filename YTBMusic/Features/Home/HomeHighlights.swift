import ImageIO
import SwiftUI
import Vision

/// Moods or genres, as tall cards paged sideways: one tapped plays at
/// once, and goes on as long as it is listened to.
struct StationsShelf: View {
    let title: String
    let channels: [Channel]
    let model: HomeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title3.bold())
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(channels) { channel in
                        StationCard(channel: channel, cover: model.channelCovers[channel.id])
                            .task { await model.loadCover(of: channel) }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

/// A channel's picture: one of its playlists' covers, and the part of it
/// between the words on it, as shares of its height and width. Nearly every
/// cover carries its playlist's title, across the middle, along the foot or
/// down a side, and often an artist's name small in a corner; a card shows
/// the part between them, the words below under its blurred foot.
struct StationCover: Equatable, Sendable {
    /// The cover as the playlist gives it.
    var pic: String?
    /// The cover at the size the card shows it.
    var url: URL?
    var top = 0.0, bottom = 1.0, left = 0.0, right = 1.0
    /// Words were found large somewhere on it: a cover they were found
    /// nowhere on has more likely had its title missed than none.
    var titled = false

    static let none = StationCover()

    /// The cover's side, and where on it the card's top left corner goes,
    /// in points, for the part between its words to fill a card of size:
    /// the words below it under the card's blurred foot, at most twice the
    /// card's height.
    func layout(_ size: CGSize) -> (side: CGFloat, x: CGFloat, y: CGFloat) {
        let side = min(size.height * 2, zoom(size) * size.height)
        let w = size.width / side
        let x = min(max(min(max(0.5 - w / 2, left), right - w), 0), 1 - w)
        return (side, x * side, min(top, 1 - size.height / side) * side)
    }

    /// How much taller than a card of size the cover is shown for that.
    func zoom(_ size: CGSize) -> CGFloat {
        max(1, 1 / (1 - top), 0.85 / max(bottom - top, 0.01),
            size.width / size.height / max(right - left, 0.01))
    }

    /// The cover, read for its words; nil when it doesn't come.
    static func read(_ pic: String) async -> StationCover? {
        guard let url = Artwork.url(pic, size: 800), let data = await ImageLoader.shared.data(for: url) else { return nil }
        guard var cover = await Task.detached(priority: .utility, operation: { blank(data) }).value else { return nil }
        cover.pic = pic
        cover.url = url
        return cover
    }

    /// The widest stretches of the picture between its rows of words, and
    /// between its columns.
    nonisolated private static func blank(_ data: Data) -> StationCover? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 512,
              ] as CFDictionary)
        else { return nil }
        // The careful reading finds pale words on pale photos; the regions
        // catch what it can't read.
        let reading = VNRecognizeTextRequest()
        reading.recognitionLevel = .accurate
        reading.usesLanguageCorrection = false
        reading.automaticallyDetectsLanguage = true
        let regions = VNDetectTextRectanglesRequest()
        try? VNImageRequestHandler(cgImage: cg).perform([reading, regions])
        let rows = (reading.results ?? []).filter { $0.confidence > 0.3 }.map(\.boundingBox)
            + (regions.results ?? []).map(\.boundingBox)
        // Words down a side read across with the picture on its side: from
        // its left, its rows are the cover's columns. One wider than a
        // column of words is the picture taken for them.
        let turned = VNDetectTextRectanglesRequest()
        try? VNImageRequestHandler(cgImage: cg, orientation: .left).perform([turned])
        let columns = (turned.results ?? []).map(\.boundingBox).filter { $0.height <= 0.4 }

        var cover = StationCover()
        // Vision's boxes run from the bottom up.
        (cover.top, cover.bottom) = widestGap(rows.map { (1 - $0.maxY, 1 - $0.minY) })
        (cover.left, cover.right) = widestGap(columns.map { ($0.minY, $0.maxY) })
        cover.titled = rows.contains { $0.height >= 0.06 }
        return cover
    }

    /// The widest stretch of 0...1 that none of spans cross, a little clear
    /// of those either side.
    nonisolated private static func widestGap(_ spans: [(Double, Double)]) -> (Double, Double) {
        var gap = (0.0, 0.0), edge = 0.0
        for (start, end) in spans.sorted(by: { $0.0 < $1.0 }) {
            if start - edge > gap.1 - gap.0 { gap = (edge, start) }
            edge = max(edge, end)
        }
        if 1 - edge > gap.1 - gap.0 { gap = (edge, 1) }
        return (gap.0 > 0 ? min(gap.0 + 0.01, gap.1) : 0, gap.1 < 1 ? max(gap.1 - 0.01, gap.0) : 1)
    }
}

/// A channel as one of its playlists' covers, the whole card of it: its
/// lower part blurs, more the lower, into the channel's color, where its
/// name stands, by a glass button that plays it, spins while it starts,
/// and waves while it plays; not over the faces most covers are of. Till
/// the cover comes, a mesh of the channel's color.
struct StationCard: View {
    let channel: Channel
    /// Nil while it is chosen.
    let cover: StationCover?

    @Environment(Player.self) private var player
    @State private var image: UIImage?

    static let size = CGSize(width: 156, height: 208)
    private static let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

    private var url: URL? { cover?.url }
    private var starting: Bool { player.startingStation == .channel(channel) }
    private var on: Bool { player.station == .channel(channel) }

    var body: some View {
        Button {
            player.startChannel(channel)
        } label: {
            ZStack(alignment: .bottomLeading) {
                channel.mesh
                if let image {
                    picture(image)
                    // The same picture, blurred in from about the middle down.
                    picture(image)
                        .blur(radius: 16, opaque: true)
                        .mask {
                            LinearGradient(stops: [.init(color: .clear, location: 0.46), .init(color: .black, location: 0.76)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .transition(.opacity)
                }
                LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: channel.shade.opacity(0.85), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                HStack(alignment: .bottom, spacing: 6) {
                    // A long name smaller, still in two lines.
                    Text(channel.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    button
                }
                .padding(12)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(Self.shape)
            .contentShape(Self.shape)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: starting) { _, now in now }
        .animation(.easeInOut(duration: 0.35), value: image)
        .animation(.easeInOut(duration: 0.2), value: starting)
        .animation(.easeInOut(duration: 0.2), value: on)
        .task(id: url) {
            guard let url else { return }
            image = ImageLoader.shared.cached(url)
            if image == nil { image = await ImageLoader.shared.image(for: url) }
        }
    }

    /// The part of the cover between its words, filling the card.
    private func picture(_ image: UIImage) -> some View {
        let at = (cover ?? .none).layout(Self.size)
        return Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: at.side, height: at.side)
            .offset(x: -at.x, y: -at.y)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            .clipped()
    }

    /// Play; a spinner while it starts; a wave while it plays.
    private var button: some View {
        ZStack {
            if starting {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            } else if on {
                Image(systemName: "waveform")
                    .font(.footnote.weight(.bold))
                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
            } else {
                Image(systemName: "play.fill")
                    .font(.footnote.weight(.bold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: 34, height: 34)
        .glassEffect(.regular, in: .circle)
    }
}

extension Channel {
    /// Its color as hue, saturation and brightness: YouTube's, mostly pale,
    /// deepened to carry white type; a grey stays a grey, and a yellow,
    /// which goes olive deepened, goes amber.
    private var hsb: (h: Double, s: Double, b: Double) {
        guard let color else { return (0.62, 0.3, 0.45) }
        let ui = UIColor(red: CGFloat(color >> 16 & 0xFF) / 255, green: CGFloat(color >> 8 & 0xFF) / 255, blue: CGFloat(color & 0xFF) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.12 { return (h, s, 0.42) }
        if (0.1..<0.2).contains(h) { return (0.09, 0.75, 0.66) }
        return (h, min(0.8, max(0.55, s)), 0.6)
    }

    /// Its color, deepened, for what goes under white type.
    var shade: Color {
        let c = hsb
        return Color(hue: c.h, saturation: c.s, brightness: c.b * 0.5)
    }

    /// Its color as a mesh: the hue a little either way, lighter at the top
    /// left, deeper at the bottom right.
    var mesh: some View {
        let c = hsb
        func tone(_ dh: Double, _ db: Double) -> Color {
            Color(hue: (c.h + dh + 1).truncatingRemainder(dividingBy: 1), saturation: c.s, brightness: min(1, c.b * db))
        }
        return MeshGradient(width: 3, height: 3, points: [
            [0, 0], [0.5, 0], [1, 0],
            [0, 0.5], [0.55, 0.45], [1, 0.5],
            [0, 1], [0.5, 1], [1, 1],
        ], colors: [
            tone(-0.03, 1.25), tone(0, 1.1), tone(0.04, 0.95),
            tone(-0.02, 1.05), tone(0.02, 0.9), tone(0.05, 0.75),
            tone(0, 0.8), tone(0.03, 0.65), tone(0.06, 0.5),
        ])
    }
}
