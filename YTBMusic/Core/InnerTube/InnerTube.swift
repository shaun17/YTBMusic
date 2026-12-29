import Foundation

/// The catalogue and signed playback use WEB_REMIX. Anonymous playback
/// uses the visionOS client, which supplies plain stream URLs.
enum InnerTube {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private static let musicAPI = "https://music.youtube.com/youtubei/v1/"
    private static let playerAPI = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"
    private static let remixName = "WEB_REMIX"
    private static let remixID = "67"
    private static let remixVersion = "1.20251020.01.00"
    private static let visionName = "VISIONOS"
    private static let visionID = "101"
    private static let visionVersion = "0.1"

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        // Cookies are the account's, set by hand: none of YouTube's own
        // come back with later requests.
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// The language YouTube Music answers in and the country whose
    /// catalogue it shows, from the device's settings.
    static var locale: (hl: String, gl: String) {
        let lang = Locale.preferredLanguages.first ?? "en"
        let hl: String
        if lang.hasPrefix("zh-Hant") || lang.hasPrefix("zh-TW") || lang.hasPrefix("zh-HK") {
            hl = "zh-TW"
        } else if lang.hasPrefix("zh") {
            hl = "zh-CN"
        } else {
            hl = String(lang.prefix { $0 != "-" })
        }
        let gl = UserDefaults.standard.string(forKey: "region")
            ?? Locale.current.region?.identifier ?? "US"
        return (hl, gl)
    }

    /// Posts body to a WEB_REMIX endpoint, as the web player does.
    static func call(_ endpoint: String, _ body: [String: Any]) async throws -> JNode {
        let url = URL(string: musicAPI + endpoint + "?prettyPrint=false")!
        return try await post(url, body, signed: true) { vd in
            let (hl, gl) = locale
            var client: [String: Any] = ["clientName": remixName, "clientVersion": remixVersion, "hl": hl, "gl": gl]
            if let vd { client["visitorData"] = vd }
            let headers = [
                "Origin": "https://music.youtube.com",
                "Referer": "https://music.youtube.com/",
                "X-YouTube-Client-Name": remixID,
                "X-YouTube-Client-Version": remixVersion,
            ]
            return (client, headers)
        }
    }

    /// Asks the visionOS client for a video's streams, in English: only by
    /// the words is a listener taken for a bot told from a song that can't
    /// be played.
    static func player(_ videoID: String) async throws -> JNode {
        let body: [String: Any] = ["videoId": videoID, "contentCheckOk": true, "racyCheckOk": true]
        return try await post(URL(string: playerAPI)!, body) { vd in
            var client: [String: Any] = [
                "clientName": visionName, "clientVersion": visionVersion, "hl": "en", "gl": locale.gl,
                "deviceMake": "Apple", "deviceModel": "RealityDevice14,1",
                "osName": "visionOS", "osVersion": "1.3.21O771",
            ]
            if let vd { client["visitorData"] = vd }
            return (client, ["X-YouTube-Client-Name": visionID, "X-YouTube-Client-Version": visionVersion])
        }
    }

    /// Opens the connections a song's first play needs, so its requests
    /// don't each wait on a TLS handshake: the player API's host, and the
    /// visitorData behind it.
    static func warmUp() {
        guard !AppNetwork.isOfflineNow else { return }
        Task.detached(priority: .utility) {
            _ = await Visitor.shared.data()
            var req = URLRequest(url: URL(string: "https://www.youtube.com/generate_204")!)
            req.httpMethod = "HEAD"
            _ = try? await session.data(for: req)
        }
    }

    /// Sends body with the context client makes, and tries once more with
    /// fresh visitorData if YouTube refuses the one it had. Offline, nothing
    /// is sent; a request that never reached YouTube says so to AppNetwork.
    private static func post(
        _ url: URL,
        _ body: [String: Any],
        signed: Bool = false,
        client: (String?) -> ([String: Any], [String: String])
    ) async throws -> JNode {
        guard !AppNetwork.isOfflineNow else { throw MusicError.offline }
        var lastError: Error = MusicError.empty
        for _ in 0..<2 {
            try Task.checkCancellation()
            let vd = await Visitor.shared.data()
            let (context, headers) = client(vd)
            var payload = body
            payload["context"] = ["client": context]
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
            if let vd { request.setValue(vd, forHTTPHeaderField: "X-Goog-Visitor-Id") }
            if signed { Auth.shared.sign(&request, origin: "https://music.youtube.com") }

            let data: Data
            let response: URLResponse
            do {
                #if DEBUG
                if DebugFaults.failsRequest() { throw URLError(.timedOut) }
                if url.lastPathComponent == "player", let (code, reason) = DebugFaults.playerFailure(signed: signed) {
                    print("[stream] simulated HTTP \(code) \(reason)")
                    response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
                    data = try JSONSerialization.data(withJSONObject: ["error": ["status": reason]])
                } else {
                    (data, response) = try await session.data(for: request)
                }
                #else
                (data, response) = try await session.data(for: request)
                #endif
            } catch {
                AppNetwork.report(error)
                throw error
            }
            // Sent to another site: a captive Wi-Fi's sign-in page.
            if let site = response.url?.site, site != url.site {
                AppNetwork.report(MusicError.captive)
                throw MusicError.captive
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if signed, let http = response as? HTTPURLResponse,
               let fields = http.allHeaderFields as? [String: String], fields.keys.contains(where: { $0.lowercased() == "set-cookie" }) {
                Auth.shared.merge(HTTPCookie.cookies(withResponseHeaderFields: fields, for: url))
            }
            let json = try? JNode.decode(data)
            if status == 200, let json { return json }
            // Not what the API answers: a captive Wi-Fi, or YouTube changed.
            if status == 200 { AppNetwork.check() }
            lastError = MusicError.http(status, json?["error", "message"].string)
            // The player can refuse a visitor the catalogue still accepts.
            // Don't replay unrelated 400s, particularly library mutations.
            let refused = status == 401 || status == 403
                || (url.lastPathComponent == "player" && status == 400 && json?["error", "status"].string == "FAILED_PRECONDITION")
            guard refused, let vd else { break }
            #if DEBUG
            print("[stream] \(url.lastPathComponent) HTTP \(status), dropping visitor")
            #endif
            await Visitor.shared.drop(vd)
        }
        throw lastError
    }
}

/// The visitorData anonymous requests carry, as a browser that has been to
/// YouTube before: fetched once, kept across launches, fetched again when
/// old or refused.
actor Visitor {
    static let shared = Visitor()

    private var value: String?
    private var fetchedAt: Date?
    private var pending: Task<String?, Never>?

    private let key = "visitorData"
    private let keyAt = "visitorDataAt"

    init() {
        value = UserDefaults.standard.string(forKey: key)
        fetchedAt = UserDefaults.standard.object(forKey: keyAt) as? Date
    }

    func data() async -> String? {
        if let value, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 6 * 3600 {
            return value
        }
        if let pending { return await pending.value }
        let task = Task { await Self.fetch() }
        pending = task
        let fresh = await task.value
        pending = nil
        if let fresh {
            value = fresh
            fetchedAt = Date()
            UserDefaults.standard.set(fresh, forKey: key)
            UserDefaults.standard.set(fetchedAt, forKey: keyAt)
        }
        return fresh ?? value
    }

    /// Forgets data, if it is still the one in use, so the next request
    /// fetches another.
    func drop(_ data: String? = nil) {
        if data == nil || data == value {
            value = nil
            fetchedAt = nil
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: keyAt)
        }
    }

    private static func fetch() async -> String? {
        let request = URLRequest(url: URL(string: "https://www.youtube.com/sw.js_data")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData)
        guard let (data, response) = try? await InnerTube.session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let body = String(data: data, encoding: .utf8)
        else { return nil }
        guard let match = body.firstMatch(of: #/"(Cg[A-Za-z0-9_%\-]{10,})"/#) else { return nil }
        return String(match.1)
    }
}
