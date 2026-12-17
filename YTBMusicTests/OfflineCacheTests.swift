import Foundation
import Testing
@testable import YTBMusic

/// What is kept beside a song's audio, read as written before and since.
struct AudioCacheMetaTests {
    @Test func readsWhatWasKeptBeforeSongsWereDescribed() throws {
        let old = #"{"size":1048576,"gain":-2.5,"duration":215.3,"chunks":[true,true]}"#
        let meta = try JSONDecoder().decode(AudioCache.Meta.self, from: Data(old.utf8))
        #expect(meta.size == 1_048_576)
        #expect(meta.track == nil)
        #expect(meta.pinned == nil)
        #expect(meta.isComplete)
    }

    @Test func keepsTheSongAcrossAWrite() throws {
        let track = Track(id: "abc123", title: "曲名", artists: [ArtistRef(id: "UC1", name: "歌手")],
                          album: AlbumRef(id: "MPREb_1", name: "专辑"), thumbnail: "https://lh3.googleusercontent.com/x=w120-h120",
                          duration: 200)
        let meta = AudioCache.Meta(size: 10, gain: 0, duration: 200, chunks: [true, false], track: track, pinned: nil)
        let back = try JSONDecoder().decode(AudioCache.Meta.self, from: JSONEncoder().encode(meta))
        #expect(back == meta)
        #expect(back.track?.title == "曲名")
        #expect(!back.isComplete)
    }

    @Test func emptyChunksAreNotComplete() {
        #expect(!AudioCache.Meta(size: 0, gain: 0, duration: nil, chunks: []).isComplete)
    }

    @Test func cacheKeysGiveBackTheVideoID() {
        #expect(AudioStream.videoID(fromKey: AudioStream.cacheKey("vid", hq: true)) == "vid")
        #expect(AudioStream.videoID(fromKey: AudioStream.cacheKey("vid", hq: false)) == "vid")
    }
}

/// Which failures mean the network, not YouTube or the song.
struct NetworkFailureTests {
    @Test(arguments: [
        URLError.Code.notConnectedToInternet, .timedOut, .cannotFindHost, .cannotConnectToHost,
        .networkConnectionLost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
        .secureConnectionFailed, .serverCertificateUntrusted,
    ])
    func networkErrorsAre(_ code: URLError.Code) {
        #expect(URLError(code).isNetworkFailure)
    }

    @Test func aCancelledRequestIsNot() {
        #expect(!URLError(.cancelled).isNetworkFailure)
        #expect(!CancellationError().isNetworkFailure)
    }

    @Test func beingOfflineOrCaptiveIs() {
        #expect(MusicError.offline.isNetworkFailure)
        #expect(MusicError.captive.isNetworkFailure)
    }

    @Test func youTubesOwnAnswersAreNot() {
        #expect(!MusicError.http(403, nil).isNetworkFailure)
        #expect(!MusicError.http(200, nil).isNetworkFailure)
        #expect(!MusicError.unavailable("x").isNetworkFailure)
        #expect(!MusicError.notCached.isNetworkFailure)
    }
}

/// A response from another site than asked is a captive Wi-Fi's.
struct SiteTests {
    @Test func hostsOfOneSiteMatch() {
        #expect(URL(string: "https://music.youtube.com/youtubei/v1/next")!.site == "youtube.com")
        #expect(URL(string: "https://rr3---sn-a5mekn6s.googlevideo.com/videoplayback")!.site
            == URL(string: "https://rr1---sn-ogul7n7z.googlevideo.com/videoplayback")!.site)
    }

    @Test func aSignInPageIsAnotherSite() {
        #expect(URL(string: "https://wifi.airline.example/login")!.site != URL(string: "https://www.youtube.com/")!.site)
    }
}
