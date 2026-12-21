import Foundation

// What the home-screen widget shows of the player. The app writes it into
// the app group each time what plays changes; the widget, another process,
// reads it there.

struct WidgetState: Codable, Equatable, Sendable {
    struct Song: Codable, Equatable, Sendable {
        var id: String
        var title: String
        var artist: String
        /// Its cover's file in `coversDirectory`, there once it has come.
        var cover: String?
    }

    /// The song playing, or paused; none when the queue is empty.
    var song: Song?
    /// Playing, or about to: true while a song loads to play.
    var isPlaying = false
    /// Asked to play, and not making sound yet.
    var isBuffering = false
    /// Where the song was, at `at`.
    var position: TimeInterval = 0
    var at: Date = .now
    /// Seconds, 0 while unknown.
    var duration: TimeInterval = 0
    var hasNext = false
    /// The songs that play after it, the first few.
    var upcoming: [Song] = []

    /// As many as the large widget lists.
    static let upcomingLimit = 4
}

// MARK: Time

extension WidgetState {
    /// When the song started and when it ends, by the clock, while it is
    /// heard: the widget's progress runs on by them on its own.
    var span: ClosedRange<Date>? {
        guard isPlaying, !isBuffering, duration > 0 else { return nil }
        let start = at.addingTimeInterval(-min(max(position, 0), duration))
        return start...start.addingTimeInterval(duration)
    }

    /// Till when playing can be believed: past the song's end, or a while
    /// into a wait, the app would have said what came next, were it there.
    var goodUntil: Date? {
        guard isPlaying else { return nil }
        if let span { return span.upperBound.addingTimeInterval(15) }
        return at.addingTimeInterval(isBuffering ? 120 : 3600)
    }

    /// The same song, not playing.
    var paused: WidgetState {
        var s = self
        s.isPlaying = false
        s.isBuffering = false
        return s
    }

    /// Whether a widget showing this would look the same showing other:
    /// where the song is, is told by the clock while it plays.
    func looksLike(_ other: WidgetState) -> Bool {
        var same = other
        same.position = position
        same.at = at
        guard same == self else { return false }
        if let span, let theirs = other.span {
            return abs(span.lowerBound.timeIntervalSince(theirs.lowerBound)) < 1.5
        }
        return abs(position - other.position) < 1
    }
}

// MARK: Files

extension WidgetState {
    static let appGroup = "group.wenren.YTBMusic"
    /// The widget's kind, as WidgetKit knows it.
    static let widgetKind = "NowPlaying"
    /// What a tap on the widget opens the app with: the full player.
    static let playerURL = URL(string: "ytbmusic://player")!

    /// Nil when the app was signed without the app group.
    private static let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    private static var fileURL: URL? { directory?.appending(path: "now-playing.json") }
    static var coversDirectory: URL? { directory?.appending(path: "covers", directoryHint: .isDirectory) }

    static func read() -> WidgetState? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(WidgetState.self, from: data)
    }

    func write() {
        guard let url = Self.fileURL, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
