import Foundation
import Testing
@testable import YTBMusic

struct AccountStreamTests {
    private func response(premium: Bool, signedIn: Bool = true) -> JNode {
        var formats = [["itag": "140", "url": "https://example.org/standard", "contentLength": "1200"]]
        if premium { formats.insert(["itag": "141", "url": "https://example.org/high"], at: 0) }
        return JNode([
            "playabilityStatus": ["status": "OK"],
            "responseContext": ["serviceTrackingParams": [["params": [
                ["key": "logged_in", "value": signedIn ? "1" : "0"],
                ["key": "yt_ad", "value": premium ? "0" : "1"]
            ]]]],
            "streamingData": ["adaptiveFormats": formats]
        ])
    }

    @Test func standardUsesAccountAudioEvenWhenPremiumIsAvailable() async throws {
        let result = try await YTMusic.accountStream("song", from: response(premium: true), high: false)
        #expect(result.stream.url.lastPathComponent == "standard")
        #expect(result.stream.size == 1200)
        #expect(result.stream.key == "song")
        #expect(result.issue == nil)
    }

    @Test func highUsesSeparateCacheWhenAvailable() async throws {
        let result = try await YTMusic.accountStream("song", from: response(premium: true), high: true)
        #expect(result.stream.url.lastPathComponent == "high")
        #expect(result.stream.hq)
        #expect(result.stream.key != AudioStream.cacheKey("song", hq: false))
    }

    @Test func nonMemberStillUsesStandardFromTheSameResponse() async throws {
        let result = try await YTMusic.accountStream("song", from: response(premium: false), high: true)
        #expect(result.issue == .noMembership)
        #expect(result.stream.url.lastPathComponent == "standard")
        #expect(!result.stream.hq)
    }

    @Test func rejectedLoginIsNotAMembershipVerdict() async {
        await #expect(throws: YTMusic.PremiumError.signedOut) {
            try await YTMusic.accountStream("song", from: response(premium: false, signedIn: false), high: true)
        }
    }
}
