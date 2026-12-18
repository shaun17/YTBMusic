import Foundation
import Testing
@testable import YTBMusic

struct PlaySourceTests {
    let jpop = PlaySource(kind: .channel, ref: "ggMPOg1uX1", title: "日本流行音乐")
    let chart = PlaySource(kind: .playlist, ref: "PL4fGSI1pDJn", title: "日本时下流行 20 曲")
    let album = PlaySource(kind: .album, ref: "MPREb_1", title: "太陽之子")

    @Test func theLatestGoesFirstOnce() {
        let once = PlaySource.adding(jpop, to: [chart])
        #expect(once == [jpop, chart])
        #expect(PlaySource.adding(chart, to: once) == [chart, jpop])
    }

    @Test func playedFromNothingChangesNothing() {
        #expect(PlaySource.adding(nil, to: [chart]) == [chart])
    }

    @Test func aRenamedSourceKeepsItsLatestName() {
        var renamed = chart
        renamed.title = "J-Pop Top 20"
        #expect(PlaySource.adding(renamed, to: [chart, jpop]).map(\.title) == ["J-Pop Top 20", "日本流行音乐"])
    }

    @Test func theOldestGoPastTheMostKept() {
        let many = (0..<PlaySource.kept).map { PlaySource(kind: .playlist, ref: "\($0)", title: "\($0)") }
        let more = PlaySource.adding(jpop, to: many)
        #expect(more.count == PlaySource.kept)
        #expect(more.first == jpop)
        #expect(!more.contains(many.last!))
    }

    @Test func groupedByKindTheMostSongsFirst() {
        let songs = [[jpop], [jpop, chart], [album], [chart], [chart], []].enumerated().map { i, sources in
            (Track(id: String(i), title: "Song"), sources)
        }
        let categories = PlaySource.Categories(songs)
        let groups = categories.groups
        #expect(groups.map(\.kind) == [.channel, .playlist, .album])
        #expect(categories.tracks(from: jpop).map(\.id) == ["0", "1"])
        #expect(groups[1].sources.first?.count == 3)
        #expect(categories.tracks(from: nil).map(\.id) == ["5"])
    }

    @Test func aSongCountsOnceForASource() {
        let song = Track(id: "1", title: "Song")
        let categories = PlaySource.Categories([(song, [jpop, jpop])])
        #expect(categories.tracks(from: jpop) == [song])
    }

    @Test func oldCacheWithoutSourcesUsesEveryCreditAndAlbum() {
        let a = ArtistRef(id: "a", name: "Artist")
        let guest = ArtistRef(id: nil, name: "Guest")
        let duet = Track(id: "1", title: "Duet", artists: [a, guest, a], album: AlbumRef(id: album.ref, name: album.title))
        let solo = Track(id: "2", title: "Solo", artists: [ArtistRef(id: "a", name: "Old name")])
        let categories = PlaySource.Categories([(duet, []), (solo, [])])
        let artists = categories.groups.first { $0.kind == .artist }?.sources ?? []
        #expect(artists.map { $0.source.title } == ["Artist", "Guest"])
        #expect(artists.map { $0.tracks.map(\.id) } == [["1", "2"], ["1"]])
        #expect(categories.tracks(from: album) == [duet])
        #expect(categories.tracks(from: nil).isEmpty)
    }

    @Test func creditsAndRecordedSourcesCoexistWithoutDuplicateCategories() {
        let artist = PlaySource(kind: .artist, ref: "Artist", title: "Artist")
        let song = Track(id: "1", title: "Song", artists: [ArtistRef(id: "UC1", name: artist.title)],
                         album: AlbumRef(id: album.ref, name: album.title))
        let radio = PlaySource(kind: .radio, ref: "seed", title: "Radio")
        let categories = PlaySource.Categories([(song, [artist, album, chart, jpop, radio])])
        #expect(categories.groups.flatMap(\.sources).count == 5)
        for source in [chart, jpop, radio, album] {
            #expect(categories.tracks(from: source) == [song])
        }
    }

    @Test func sameNameDifferentIDsStaySeparateAndBlankCreditsAreUnclassified() {
        let a = Track(id: "1", title: "Song", artists: [ArtistRef(id: "a", name: "Same")])
        let b = Track(id: "2", title: "Song", artists: [ArtistRef(id: "b", name: "Same")])
        let blank = Track(id: "3", title: "Song", artists: [ArtistRef(id: nil, name: "  ")],
                          album: AlbumRef(id: nil, name: " "))
        let categories = PlaySource.Categories([(a, []), (b, []), (blank, [])])
        #expect(categories.groups.first?.sources.count == 2)
        #expect(categories.tracks(from: nil) == [blank])
    }

    @Test func metaKeptBeforeReadsWithoutSources() throws {
        let old = #"{"size":10,"gain":0,"chunks":[true]}"#
        let meta = try JSONDecoder().decode(AudioCache.Meta.self, from: Data(old.utf8))
        #expect(meta.sources == nil)
    }

    @Test func metaKeepsItsSources() throws {
        let meta = AudioCache.Meta(size: 10, gain: 0, duration: nil, chunks: [true], track: nil, pinned: nil, sources: [jpop, album])
        let back = try JSONDecoder().decode(AudioCache.Meta.self, from: JSONEncoder().encode(meta))
        #expect(back.sources == [jpop, album])
    }
}
