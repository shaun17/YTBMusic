import Foundation

/// Songs that failed one after another, none heard between them. One that
/// won't play is passed over; several in a row, and it isn't the songs:
/// the queue stops, back at the first of them, rather than run to its end.
struct FailureRun {
    private(set) var count = 0
    /// Where the run began.
    private(set) var first: (index: Int, id: String)?

    mutating func failed(_ id: String, at index: Int) {
        if first == nil { first = (index, id) }
        count += 1
    }

    /// Whether the song after the last that failed is worth a try.
    func goesOn(upTo limit: Int) -> Bool { count < limit }

    /// A song was heard, or one chosen by hand.
    mutating func over() { self = FailureRun() }

    /// Where to go back to, once the run stops the queue: nowhere if it is
    /// there already, or the queue has changed since.
    func goesBack(from index: Int, in ids: [String]) -> Int? {
        guard count > 1, let first, first.index != index, ids.indices.contains(first.index), ids[first.index] == first.id else { return nil }
        return first.index
    }
}
