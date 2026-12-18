import Foundation
import Testing
@testable import YTBMusic

struct GenreTests {
    private let artist = ArtistRef(id: "artist", name: "Singer")
    private let pop = PlaySource(kind: .channel, ref: "jp", title: "日本流行音乐")

    @Test func matchRequiresBothCreditsAndTitleAndPrefersMatchingDuration() {
        let track = Track(id: "one", title: "Night（合作音乐人：Guest）", artists: [artist], duration: 198,
                          videoType: VideoType.song)
        let wrongArtist = GenreLookup.Song(trackName: "Night", artistName: "Another Singer", primaryGenreName: "Rock", trackTimeMillis: 198000)
        let wrongTitle = GenreLookup.Song(trackName: "Night (Remix)", artistName: "Singer", primaryGenreName: "Dance", trackTimeMillis: 198000)
        let long = GenreLookup.Song(trackName: "Night", artistName: "Singer", primaryGenreName: "Pop", trackTimeMillis: 326000)
        let close = GenreLookup.Song(trackName: "Night", artistName: "Singer", primaryGenreName: "Pop", trackTimeMillis: 204000)
        let best = GenreLookup.Song(trackName: "Night (feat. Guest)", artistName: "Singer", primaryGenreName: "R&B/Soul", trackTimeMillis: 198300)
        #expect(GenreLookup.match([wrongArtist, wrongTitle, long], for: track) == nil)
        #expect(GenreLookup.match([wrongArtist, close, best], for: track) == .soul)
    }

    @Test func videoTitleAndLongerCreditsStillMatch() {
        let video = Track(id: "two", title: "Singer - Sunrise (Official Video)", artists: [.init(id: nil, name: "Video Channel")],
                          duration: 252, videoType: VideoType.official)
        let result = GenreLookup.Song(trackName: "Sunrise", artistName: "Singer", primaryGenreName: "Hip-Hop/Rap", trackTimeMillis: 175000)
        #expect(GenreLookup.match([result], for: video) == .hipHop)
    }

    @Test func chartsAndMoodsAreNotStyles() {
        let chart = PlaySource(kind: .playlist, ref: "p", title: "Rock")
        let mood = PlaySource(kind: .channel, ref: "m", title: "放松")
        #expect(MusicGenre.channel(in: [chart, mood]) == nil)
        #expect(MusicGenre.channel(in: [mood, pop]) == .pop)
    }

    @Test @MainActor func correctionWinsOverALateResponseAndPersistsUntilReset() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GenreStore(defaults: defaults)
        store.set(.jazz, for: "song")
        store.record(.rock, for: "song")
        let restored = GenreStore(defaults: defaults)
        #expect(restored.genre(for: "song", sources: [pop]) == .jazz)
        restored.set(nil, for: "song")
        #expect(restored.genre(for: "song", sources: [pop]) == .pop)
        #expect(restored.genre(for: "song", sources: []) == .rock)
        #expect(!restored.needsLookup("song", sources: []))
        restored.keepOnly([])
        #expect(GenreStore(defaults: defaults).needsLookup("song", sources: []))
    }

    @Test @MainActor func anUnsuccessfulMatchIsRetriedButManualOtherIsNot() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GenreStore(defaults: defaults)
        store.record(nil, for: "song")
        #expect(store.genre(for: "song", sources: []) == .other)
        #expect(!store.needsLookup("song", sources: []))
        #expect(store.needsLookup("song", sources: [], now: .distantFuture))
        store.set(.other, for: "song")
        #expect(!store.needsLookup("song", sources: [], now: .distantFuture))
    }
}
