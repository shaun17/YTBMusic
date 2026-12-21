import Foundation

/// The music cut off by another app's sound, a video's or a call's: whether
/// it goes on once that ends. It does only if it was playing, and nobody
/// has paused or played it by hand since.
struct Interruption {
    /// When it was cut off, while it waits to go on.
    private(set) var since: Date?
    /// When the player last stopped without being asked to.
    private var stoppedAt: Date?

    var isWaiting: Bool { since != nil }

    /// The player stopped by itself: often the first sign of being cut off,
    /// come just before the word of it.
    mutating func playerStopped(at now: Date = .now) {
        stoppedAt = now
    }

    /// Cut off, by the system's word.
    mutating func began(whilePlaying playing: Bool, at now: Date = .now) {
        // Cut off again while it waits: it still does.
        guard since == nil else { return }
        let justStopped = stoppedAt.map { now.timeIntervalSince($0) < 2 } ?? false
        if playing || justStopped { since = now }
    }

    /// Played or paused by hand, or gone on: nothing waits any more.
    mutating func settled() {
        since = nil
        stoppedAt = nil
    }

    /// Whether coming back to the app is enough for it to go on: soon after,
    /// it is what the listener left; hours on, it would only startle.
    func goesOnWhenBack(at now: Date = .now) -> Bool {
        guard let since else { return false }
        return now.timeIntervalSince(since) < 10 * 60
    }
}
