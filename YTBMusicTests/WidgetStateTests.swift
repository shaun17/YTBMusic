import Foundation
import Testing
@testable import YTBMusic

/// What the widget makes of what the player said, by the clock.
struct WidgetStateTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func state(playing: Bool = true, buffering: Bool = false, at position: TimeInterval = 60,
                       of duration: TimeInterval = 200, after seconds: TimeInterval = 0) -> WidgetState {
        WidgetState(song: .init(id: "a", title: "A", artist: "X"), isPlaying: playing, isBuffering: buffering,
                    position: position, at: now.addingTimeInterval(seconds), duration: duration)
    }

    @Test func aSongHeardRunsFromItsStartToItsEnd() {
        let span = state().span
        #expect(span?.lowerBound == now.addingTimeInterval(-60))
        #expect(span?.upperBound == now.addingTimeInterval(140))
    }

    @Test func timeStandsStillUnlessHeard() {
        #expect(state(playing: false).span == nil)
        #expect(state(buffering: true).span == nil)
        #expect(state(of: 0).span == nil)
    }

    @Test func aPositionPastTheEndStaysWithinTheSong() {
        #expect(state(at: 205, of: 200).span?.upperBound == now)
    }

    @Test func playingIsBelievedTillAfterTheSong() throws {
        let until = try #require(state().goodUntil)
        #expect(until > now.addingTimeInterval(140))
        #expect(until < now.addingTimeInterval(200))
        #expect(state(buffering: true).goodUntil != nil)
        #expect(state(of: 0).goodUntil != nil)
        #expect(state(playing: false).goodUntil == nil)
    }

    @Test func pausedKeepsTheSongAndWhereItWas() {
        let paused = state(buffering: true).paused
        #expect(!paused.isPlaying && !paused.isBuffering)
        #expect(paused.song?.id == "a")
        #expect(paused.position == 60)
    }

    @Test func playingOnLooksTheSame() {
        #expect(state().looksLike(state(at: 90, after: 30)))
        // A tick late or early is not worth drawing again for.
        #expect(state().looksLike(state(at: 91, after: 30)))
    }

    @Test func aSeekLooksDifferent() {
        #expect(!state().looksLike(state(at: 120, after: 30)))
        #expect(!state(playing: false).looksLike(state(playing: false, at: 0)))
    }

    @Test func aPauseHeldLooksTheSame() {
        #expect(state(playing: false).looksLike(state(playing: false, after: 500)))
    }

    @Test func anotherSongStateOrQueueLooksDifferent() {
        var other = state()
        other.song?.id = "b"
        #expect(!state().looksLike(other))
        #expect(!state().looksLike(state(playing: false)))
        other = state()
        other.upcoming = [.init(id: "c", title: "C", artist: "Y")]
        #expect(!state().looksLike(other))
    }

    @Test func survivesBeingWrittenAndRead() throws {
        var s = state()
        s.upcoming = [.init(id: "c", title: "C", artist: "Y", cover: "c.jpg")]
        #expect(try JSONDecoder().decode(WidgetState.self, from: JSONEncoder().encode(s)) == s)
    }
}
