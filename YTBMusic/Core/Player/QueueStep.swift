import Foundation

/// Where the queue goes from a song, past the ones that can't play now
/// (not cached, offline): where to go next, back, or start.
enum QueueStep {
    /// The first playable song after i; wrapping, round from the start as
    /// far as i itself.
    static func next(after i: Int, count: Int, wraps: Bool, playable: (Int) -> Bool) -> Int? {
        guard count > 0 else { return nil }
        if i + 1 < count, let n = (max(i + 1, 0) ..< count).first(where: playable) { return n }
        guard wraps else { return nil }
        return (0 ... min(max(i, 0), count - 1)).first(where: playable)
    }

    /// The last playable song before i.
    static func previous(before i: Int, playable: (Int) -> Bool) -> Int? {
        guard i > 0 else { return nil }
        return (0 ..< i).last(where: playable)
    }

    /// Where a list starts playing from i: i if it can, else the next one
    /// that can, else the first.
    static func start(at i: Int, count: Int, playable: (Int) -> Bool) -> Int? {
        guard count > 0 else { return nil }
        let s = min(max(i, 0), count - 1)
        return (s ..< count).first(where: playable) ?? (0 ..< s).first(where: playable)
    }
}
