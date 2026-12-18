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
        let groups = PlaySource.groups([[jpop], [jpop, chart], [album], [chart], [chart], []])
        #expect(groups.map(\.kind) == [.channel, .playlist, .album])
        #expect(groups[0].sources == [PlaySource.Count(source: jpop, count: 2)])
        #expect(groups[1].sources.first?.count == 3)
    }

    @Test func aSongCountsOnceForASource() {
        let groups = PlaySource.groups([[jpop, jpop]])
        #expect(groups.first?.sources.first?.count == 1)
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
