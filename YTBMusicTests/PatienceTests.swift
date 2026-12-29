import Foundation
import Testing
@testable import YTBMusic

/// What is waited out, and what has the song passed over: once, YouTube
/// answering 500 a single time was enough to change the song.
struct PatienceTests {
    @Test(arguments: [408, 429, 500, 503, 403, 401])
    func aServerInTroubleIsAskedAgain(_ status: Int) {
        #expect(MusicError.http(status, nil).isPassing)
    }

    @Test func aVisitorRefusedIsNotTheSongsFault() {
        #expect(MusicError.http(400, "Precondition check failed.").isPassing)
        #expect(!MusicError.http(400, "Request contains an invalid argument.").isPassing)
        #expect(YTMusic.takesForBot("Sign in to confirm you’re not a bot"))
        #expect(MusicError.tryAgain.isPassing)
    }

    @Test func aSongThatCannotBePlayedIsPassedOver() {
        #expect(!YTMusic.takesForBot("Sign in to confirm your age"))
        #expect(!MusicError.unavailable("Video unavailable").isPassing)
        #expect(!MusicError.notCached.isPassing)
    }

    @Test func theNetworksTroubleIsFoundUnderThePlayersError() {
        #expect(URLError(.timedOut).isPassing)
        #expect(!URLError(.cancelled).isPassing)
        let under = NSError(domain: "AVFoundationErrorDomain", code: -11800,
                            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: -1008)])
        #expect(under.isPassing)
        #expect(!NSError(domain: "AVFoundationErrorDomain", code: -11828).isPassing)
    }

    /// The log is shared from Settings: a stream's address says the listener's.
    @Test func theLogKeepsAddressesOut() {
        let e = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://x.googlevideo.com/?ip=1.2.3.4"])
        #expect(!e.logged.contains("1.2.3.4"))
    }
}
