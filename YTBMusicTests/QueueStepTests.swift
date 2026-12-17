import Testing
@testable import YTBMusic

/// Where the queue goes past songs that can't play now.
struct QueueStepTests {
    /// Songs 0…count-1, the ones in `cached` playable.
    private func playable(_ cached: Set<Int>) -> (Int) -> Bool { { cached.contains($0) } }

    @Test func nextSkipsWhatCannotPlay() {
        #expect(QueueStep.next(after: 0, count: 5, wraps: false, playable: playable([0, 3, 4])) == 3)
    }

    @Test func nextStopsAtTheEndWithoutWrapping() {
        #expect(QueueStep.next(after: 3, count: 5, wraps: false, playable: playable([0, 3])) == nil)
    }

    @Test func nextWrapsToTheFirstPlayable() {
        #expect(QueueStep.next(after: 3, count: 5, wraps: true, playable: playable([1, 3])) == 1)
    }

    @Test func nextWrapsBackToItselfWhenAloneInTheQueue() {
        #expect(QueueStep.next(after: 2, count: 5, wraps: true, playable: playable([2])) == 2)
    }

    @Test func nextFindsNothingWhenNothingPlays() {
        #expect(QueueStep.next(after: 0, count: 3, wraps: true, playable: playable([])) == nil)
        #expect(QueueStep.next(after: 0, count: 0, wraps: true, playable: playable([0])) == nil)
    }

    @Test func previousSkipsBackOverWhatCannotPlay() {
        #expect(QueueStep.previous(before: 4, playable: playable([0, 1, 4])) == 1)
    }

    @Test func previousFindsNothingBeforeTheFirst() {
        #expect(QueueStep.previous(before: 0, playable: playable([0])) == nil)
        #expect(QueueStep.previous(before: 3, playable: playable([3, 4])) == nil)
    }

    @Test func startKeepsAPlayableStart() {
        #expect(QueueStep.start(at: 2, count: 5, playable: playable([0, 2])) == 2)
    }

    @Test func startMovesOnFromAnUncachedOne() {
        #expect(QueueStep.start(at: 1, count: 5, playable: playable([0, 3])) == 3)
    }

    @Test func startGoesRoundWhenNothingAfterPlays() {
        #expect(QueueStep.start(at: 3, count: 5, playable: playable([1])) == 1)
    }

    @Test func startFindsNothingWhenNothingPlays() {
        #expect(QueueStep.start(at: 0, count: 4, playable: playable([])) == nil)
    }
}
