import Testing
@testable import YTBMusic

struct HomeFilterTests {
    private let arijit = ArtistRef(id: "UCDxKh1gFWeYsqePvgVzmPoQ", name: "阿里吉特·辛格")

    private func list(_ title: String, _ subtitle: String = "播放列表 • YouTube Music") -> MusicItem {
        .playlist(PlaylistItem(id: title, title: title, subtitle: subtitle))
    }

    private func song(_ title: String, _ artists: ArtistRef...) -> MusicItem {
        .track(Track(id: title, title: title, artists: artists))
    }

    @Test func listsByTheirTitle() {
        for title in ["宝莱坞和印度本土音乐", "Bollywood & Indian", "Punjabi Workout", "Desi Hip Hop Workout", "托莱坞浪漫", "印地语忧郁音乐", "New Indian Pop"] {
            #expect(HomeFilter.isIndian(list(title)), "\(title)")
        }
        for title in ["印度尼西亚流行音乐", "Indiana Jones", "Indie 2026", "Design & Focus", "轻松愉悦的经典摇滚乐"] {
            #expect(!HomeFilter.isIndian(list(title)), "\(title)")
        }
    }

    @Test func listsByWhoIsOnThem() {
        #expect(HomeFilter.isIndian(list("EKDUM", "Karan Aujla、Dhanda Nyoliwala、Mxrci、Cheema Y")))
        #expect(!HomeFilter.isIndian(list("'90s Alternative", "Nirvana、Red Hot Chili Peppers、Pearl Jam、Smashing Pumpkins")))
    }

    @Test func songsByTheirArtists() {
        #expect(HomeFilter.isIndian(song("Chaleya", arijit)))
        #expect(HomeFilter.isIndian(song("Metro", ArtistRef(name: "Arijit Singh和Pritam"))))
        #expect(HomeFilter.isIndian(song("तुम ही हो", ArtistRef(name: "?"))))
    }

    @Test func songsThatOnlySoundLikeIt() {
        #expect(!HomeFilter.isIndian(song("Indian Summer", ArtistRef(id: "UCdoors", name: "The Doors"))))
        #expect(!HomeFilter.isIndian(song("Hindi Na Nga", ArtistRef(id: "UCopm", name: "This Band"))))
        // One Indian guest among three.
        #expect(!HomeFilter.isIndian(song("Sapphire", ArtistRef(id: "UCed", name: "Ed Sheeran"), ArtistRef(id: "UCx", name: "X"), arijit)))
    }

    @Test func aShelfWithNothingElseGoes() {
        let mixed = Shelf(id: "1", title: "推荐", items: [song("Chaleya", arijit), song("Last Christmas", ArtistRef(id: "UCw", name: "Wham!"))], style: .rows)
        let only = Shelf(id: "2", title: "推荐", items: [song("Chaleya", arijit)], style: .rows)
        let named = Shelf(id: "3", title: "Bollywood hits", items: [song("Last Christmas", ArtistRef(id: "UCw", name: "Wham!"))], style: .rows)
        let kept = HomeFilter.shelves([mixed, only, named])
        #expect(kept.map(\.id) == ["1"])
        #expect(kept.first?.items.map(\.title) == ["Last Christmas"])
    }

    @Test func theGenreTileGoes() {
        let genres = ChannelGroup(title: "流派", channels: [Channel(id: "a", title: "宝莱坞和印度本土音乐"), Channel(id: "b", title: "爵士乐")])
        #expect(HomeFilter.groups([genres]).first?.channels.map(\.id) == ["b"])
    }
}
