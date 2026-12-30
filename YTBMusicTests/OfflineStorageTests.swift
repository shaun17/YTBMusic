import Foundation
import Testing
@testable import YTBMusic

/// What goes when the cache is over its limit.
struct EvictionTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func file(_ key: String, _ mb: Int64, minutesAgo: Double, complete: Bool = true, pinned: Bool = false) -> AudioCache.CachedFile {
        AudioCache.CachedFile(key: key, bytes: mb << 20, modified: now.addingTimeInterval(-minutesAgo * 60),
                              complete: complete, pinned: pinned)
    }

    @Test func nothingGoesWithinTheLimit() {
        let files = [file("a", 4, minutesAgo: 100), file("b", 4, minutesAgo: 50)]
        #expect(AudioCache.evictions(files, limit: 8 << 20, protected: [], now: now).isEmpty)
    }

    @Test func theLeastLatelyPlayedGoFirst() {
        let files = [file("new", 4, minutesAgo: 1), file("old", 4, minutesAgo: 300), file("mid", 4, minutesAgo: 60)]
        #expect(AudioCache.evictions(files, limit: 8 << 20, protected: [], now: now) == ["old"])
        #expect(AudioCache.evictions(files, limit: 4 << 20, protected: [], now: now) == ["old", "mid"])
    }

    @Test func stalePartsGoBeforeWholeSongs() {
        let files = [file("whole", 4, minutesAgo: 900), file("part", 1, minutesAgo: 20, complete: false), file("recent", 4, minutesAgo: 2)]
        #expect(AudioCache.evictions(files, limit: 8 << 20, protected: [], now: now) == ["part"])
        #expect(AudioCache.evictions(files, limit: 4 << 20, protected: [], now: now) == ["part", "whole"])
    }

    @Test func aPartFetchedLatelyStays() {
        let files = [file("whole", 4, minutesAgo: 900), file("fetching", 4, minutesAgo: 2, complete: false)]
        #expect(AudioCache.evictions(files, limit: 4 << 20, protected: [], now: now) == ["whole"])
    }

    @Test func pinnedAndProtectedStay() {
        let files = [file("pinned", 4, minutesAgo: 900, pinned: true), file("playing", 4, minutesAgo: 800), file("other", 4, minutesAgo: 1)]
        #expect(AudioCache.evictions(files, limit: 4 << 20, protected: ["playing"], now: now) == ["other"])
    }
}

/// Which downloads are let go once there are a dozen.
struct DownloadRegistryTests {
    /// A song idle between two reads was let go as it played: its next read
    /// found nothing, and the queue went on to the next song.
    @Test func theSongPlayingIsKept() {
        AudioCache.setPlaying("playing")
        defer { AudioCache.setPlaying(nil) }
        let playing = AudioDownload.shared("playing"), idle = AudioDownload.shared("idle0")
        for i in 1..<20 { _ = AudioDownload.shared("idle\(i)") }
        #expect(AudioDownload.shared("playing") === playing)
        #expect(AudioDownload.shared("idle0") !== idle)
    }
}

/// One copy of a cover, whatever size it is asked at.
struct ArtworkKeyTests {
    @Test func googleusercontentSizesShareAKey() {
        let small = URL(string: "https://lh3.googleusercontent.com/abc=w120-h120-l90-rj")!
        let big = URL(string: "https://lh3.googleusercontent.com/abc=w600-h600-p-l90-rj")!
        #expect(Artwork.key(for: small) == Artwork.key(for: big))
        #expect(Artwork.key(for: small) == "https://lh3.googleusercontent.com/abc")
    }

    @Test func aVideosThumbnailsShareAKey() {
        let mq = URL(string: "https://i.ytimg.com/vi/7iPbiDqlYMc/mqdefault.jpg")!
        let hq = URL(string: "https://i.ytimg.com/vi/7iPbiDqlYMc/hq720.jpg")!
        #expect(Artwork.key(for: mq) == "yt:7iPbiDqlYMc")
        #expect(Artwork.key(for: hq) == "yt:7iPbiDqlYMc")
    }

    @Test func otherPicturesKeepTheirURL() {
        let other = URL(string: "https://example.com/cover.jpg")!
        #expect(Artwork.key(for: other) == other.absoluteString)
    }

    @Test func aTracksArtworkAtAnySizeSharesAKey() {
        let t = Track(id: "x", title: "t", thumbnail: "https://lh3.googleusercontent.com/abc=w60-h60-l90-rj")
        #expect(Artwork.key(for: t.artwork(120)!) == Artwork.key(for: t.artwork(600)!))
    }
}
