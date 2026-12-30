import Foundation

/// Where a song is to stop. AVFoundation takes YouTube's fragmented MP4,
/// played from disk, for twice its length, and plays silence after the song.
enum SongEnd {
    /// Where to set the end: by the stream's length, or for want of it the
    /// one the song is listed with. Nil when neither is known.
    static func time(stream: TimeInterval?, listed: TimeInterval?) -> TimeInterval? {
        // The stream's length counts the encoder's priming too, a little
        // past the last sample, where AVPlayer would wait for more.
        if let stream, stream > 0 { return max(1, stream - 0.3) }
        // Listed in whole seconds: up to one more may be music.
        if let listed, listed > 0 { return listed + 1 }
        return nil
    }

    /// Whether the clock ran on past the song, its end not having stopped it.
    static func isPast(_ position: TimeInterval, duration: TimeInterval) -> Bool {
        duration > 0 && position > duration + 1.5
    }

    /// Whether a song said to have ended was only cut short: AVPlayer takes
    /// a piece it is refused for the end. One that ended there `before`,
    /// loaded again, ends there.
    static func isEarly(_ position: TimeInterval, duration: TimeInterval, before: TimeInterval?) -> Bool {
        guard duration > 0, position < duration - 5 else { return false }
        return before.map { abs(position - $0) > 3 } ?? true
    }
}
