import Foundation
import Testing
@testable import YTBMusic

/// When music cut off by another app's sound goes on again.
struct InterruptionTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func whatPlayedWaitsToGoOn() {
        var i = Interruption()
        i.began(whilePlaying: true, at: now)
        #expect(i.isWaiting)
    }

    @Test func whatWasPausedStaysPaused() {
        var i = Interruption()
        i.began(whilePlaying: false, at: now)
        #expect(!i.isWaiting)
    }

    @Test func aPlayerStoppedJustBeforeTheWordCameWasPlaying() {
        var i = Interruption()
        i.playerStopped(at: now)
        i.began(whilePlaying: false, at: now.addingTimeInterval(0.5))
        #expect(i.isWaiting)
    }

    @Test func aPlayerStoppedLongBeforeWasNot() {
        var i = Interruption()
        i.playerStopped(at: now)
        i.began(whilePlaying: false, at: now.addingTimeInterval(30))
        #expect(!i.isWaiting)
    }

    @Test func pausedByHandNothingWaits() {
        var i = Interruption()
        i.playerStopped(at: now)
        i.settled()
        i.began(whilePlaying: false, at: now.addingTimeInterval(0.5))
        #expect(!i.isWaiting)
        i.began(whilePlaying: true, at: now)
        i.settled()
        #expect(!i.isWaiting)
    }

    @Test func cutOffTwiceItStillWaits() {
        var i = Interruption()
        i.began(whilePlaying: true, at: now)
        i.began(whilePlaying: false, at: now.addingTimeInterval(60))
        #expect(i.since == now)
    }

    @Test func backInTheAppItGoesOnOnlySoonAfter() {
        var i = Interruption()
        #expect(!i.goesOnWhenBack(at: now))
        i.began(whilePlaying: true, at: now)
        #expect(i.goesOnWhenBack(at: now.addingTimeInterval(5 * 60)))
        #expect(!i.goesOnWhenBack(at: now.addingTimeInterval(3 * 3600)))
    }
}
