import Testing
@testable import YTBMusic

/// Where a song stops, and when it is taken to have run on past that.
struct SongEndTests {
    @Test func theStreamsLengthComesFirst() throws {
        let end = try #require(SongEnd.time(stream: 213.1, listed: 300))
        #expect(abs(end - 212.8) < 0.001)
        #expect(SongEnd.time(stream: 0.5, listed: nil) == 1)
    }

    @Test func theListedLengthStandsIn() {
        #expect(SongEnd.time(stream: nil, listed: 213) == 214)
        #expect(SongEnd.time(stream: 0, listed: 213) == 214)
        #expect(SongEnd.time(stream: nil, listed: nil) == nil)
        #expect(SongEnd.time(stream: nil, listed: 0) == nil)
    }

    @Test func pastTheEnd() {
        #expect(SongEnd.isPast(215, duration: 213))
        // The end set by the listed length comes first.
        #expect(!SongEnd.isPast(214, duration: 213))
        #expect(!SongEnd.isPast(500, duration: 0))
    }
}
