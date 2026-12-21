import UIKit
import WidgetKit

/// Tells the home-screen widget what plays: a WidgetState in the app group,
/// and the covers it shows beside it.
@MainActor
final class WidgetPublisher {
    static let shared = WidgetPublisher()

    /// What the widget was last told, from an earlier launch at first.
    private var published = WidgetState.read()
    private var pending: Task<Void, Never>?
    private var coversTask: Task<Void, Never>?
    /// The covers' files, once all are there.
    private var keptCovers: Set<String> = []

    /// Covers are kept at the size of the largest the widget shows.
    private nonisolated static let coverSide = 480

    private init() {
        // Quit from the app switcher, it plays no more.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WidgetPublisher.shared.tell(Self.state(of: .shared).paused) }
        }
    }

    /// The player changed: told in a moment, as one change often comes as
    /// several. Never at once, since the player calls this while it is
    /// being made.
    func playerChanged() {
        guard pending == nil else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(150))
            pending = nil
            publish()
        }
    }

    func publish() {
        let player = Player.shared
        tell(Self.state(of: player))
        keepCovers(Self.shown(by: player))
    }

    private func tell(_ state: WidgetState) {
        if let published, published.looksLike(state) { return }
        published = state
        state.write()
        Self.reload()
    }

    private static func reload() {
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetState.widgetKind)
    }

    // MARK: State

    private static func state(of player: Player) -> WidgetState {
        WidgetState(
            song: player.current.map(song),
            isPlaying: player.isPlaying,
            isBuffering: player.isPlaying && player.isBuffering,
            position: player.position,
            at: .now,
            duration: player.duration,
            hasNext: player.hasNext,
            upcoming: upcoming(of: player).map(song)
        )
    }

    /// The next songs that will play: offline, only those cached.
    private static func upcoming(of player: Player) -> [Track] {
        Array(player.upcoming.lazy.filter(player.canPlay).prefix(WidgetState.upcomingLimit))
    }

    private static func shown(by player: Player) -> [Track] {
        (player.current.map { [$0] } ?? []) + upcoming(of: player)
    }

    private static func song(_ track: Track) -> WidgetState.Song {
        WidgetState.Song(id: track.id, title: track.title, artist: track.artistLine, cover: coverURL(track).map(coverName))
    }

    // MARK: Covers

    /// At the size the lock screen and the cached songs' covers have too.
    private static func coverURL(_ track: Track) -> URL? { track.artwork(CoverStore.size) }

    private static func coverName(_ url: URL) -> String { CoverStore.fileURL(for: url).lastPathComponent }

    /// Puts the covers of tracks where the widget finds them, the song
    /// playing's first, and lets go of the others. The widget is told again
    /// when some came after it was.
    private func keepCovers(_ tracks: [Track]) {
        let urls = tracks.compactMap(Self.coverURL)
        let names = Set(urls.map(Self.coverName))
        guard names != keptCovers, let directory = WidgetState.coversDirectory else { return }
        coversTask?.cancel()
        coversTask = Task {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var missing = false, unseen = false
            for (i, url) in urls.enumerated() {
                let file = directory.appending(path: Self.coverName(url))
                guard !FileManager.default.fileExists(atPath: file.path) else { continue }
                let image = await ImageLoader.shared.image(for: url)
                guard !Task.isCancelled else { return }
                guard let image else {
                    missing = true
                    continue
                }
                await Self.save(image, to: file)
                guard !Task.isCancelled else { return }
                // The song playing's shows at once; the others' together.
                if i == 0 { Self.reload() } else { unseen = true }
            }
            if unseen { Self.reload() }
            Self.sweep(directory, keeping: names)
            // One that didn't come is asked for again at the next change.
            if !missing { keptCovers = names }
        }
    }

    @concurrent private nonisolated static func save(_ image: UIImage, to file: URL) async {
        let side = CGFloat(coverSide)
        guard image.size.width > 0, image.size.height > 0 else { return }
        let scale = max(side / image.size.width, side / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // Cropped to the square it shows in.
        let data = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            .jpegData(withCompressionQuality: 0.85) { _ in
                image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
            }
        try? data.write(to: file, options: .atomic)
    }

    private static func sweep(_ directory: URL, keeping names: Set<String>) {
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
