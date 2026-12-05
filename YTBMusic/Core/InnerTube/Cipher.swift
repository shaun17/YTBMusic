import Foundation
import JavaScriptCore

/// The web client's streams come with their URLs scrambled, as YouTube's
/// player script unscrambles them: the signature ("s", put back as "sig"),
/// and the "n" that a stream serves slowly without. yt-dlp's solver
/// (github.com/yt-dlp/ejs, the Unlicense, with meriyah, ISC, and astring,
/// MIT) finds the player's functions for both; they run in JavaScriptCore.
///
/// Working a player out takes seconds, so it is done once per version of the
/// player and kept on disk; the version is asked again every few hours.
actor PlayerSolver {
    static let shared = PlayerSolver()

    private struct Prepared {
        let version: String
        /// The signatureTimestamp the player's streams are scrambled for.
        let sts: Int
        let context: JSContext
        let result: JSValue
    }

    private var current: Prepared?
    private var checkedAt: Date?
    private static let recheck: TimeInterval = 6 * 3600

    /// Directory the solver's scripts are read from: the app's bundle, or,
    /// outside an app, `YTB_EJS_DIR`.
    nonisolated static var scriptsDirectory: URL? {
        if let u = Bundle.main.url(forResource: "yt.solver.core", withExtension: "js") {
            return u.deletingLastPathComponent()
        }
        return ProcessInfo.processInfo.environment["YTB_EJS_DIR"].map { URL(fileURLWithPath: $0) }
    }

    private static var cacheDirectory: URL {
        let dir = URL.cachesDirectory.appending(path: "players", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Works the current player out ahead of the first song that needs it.
    func prepare() async {
        _ = try? await solver()
    }

    func signatureTimestamp() async throws -> Int {
        try await solver().sts
    }

    /// Where a format of the web client's streams serves: its url, or its
    /// signatureCipher, unscrambled.
    func streamURL(_ format: JNode) async throws -> URL {
        var raw = format["url"].string ?? ""
        var sig: String?
        var sp = "signature"
        if raw.isEmpty, let cipher = format["signatureCipher"].string {
            let items = URLComponents(string: "?" + cipher)?.queryItems ?? []
            raw = items.first { $0.name == "url" }?.value ?? ""
            sig = items.first { $0.name == "s" }?.value
            if let p = items.first(where: { $0.name == "sp" })?.value, !p.isEmpty { sp = p }
        }
        guard var comps = URLComponents(string: raw), !raw.isEmpty else { throw MusicError.unavailable("音频地址缺失") }
        var items = comps.queryItems ?? []
        let n = items.first { $0.name == "n" }?.value
        if sig == nil, n == nil, let url = comps.url { return url }

        let p = try await solver()
        func call(_ name: String, _ arg: String) throws -> String {
            guard let out = p.result.objectForKeyedSubscript(name)?.call(withArguments: [arg]),
                  !out.isUndefined, let s = out.toString(), !s.isEmpty
            else { throw MusicError.unavailable("播放器解码失败") }
            return s
        }
        if let sig {
            items.removeAll { $0.name == sp }
            items.append(URLQueryItem(name: sp, value: try call("sig", sig)))
        }
        if let n, let i = items.firstIndex(where: { $0.name == "n" }) {
            items[i].value = try call("n", n)
        }
        // Encoded strictly: a "+" left bare would read as a space.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.~"))
        comps.percentEncodedQuery = items.map {
            "\($0.name)=\(($0.value ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
        guard let url = comps.url else { throw MusicError.unavailable("音频地址无效") }
        return url
    }

    // MARK: -

    private func solver() async throws -> Prepared {
        if let current, let checkedAt, Date().timeIntervalSince(checkedAt) < Self.recheck {
            return current
        }
        let version: String
        do {
            version = try await Self.playerVersion()
        } catch {
            if let current { return current }
            throw error
        }
        checkedAt = Date()
        if let current, current.version == version { return current }
        let fresh = try await Self.load(version)
        current = fresh
        return fresh
    }

    /// Which player YouTube's embeds load, from the few lines of its iframe API.
    private static func playerVersion() async throws -> String {
        let (data, _) = try await InnerTube.session.data(from: URL(string: "https://www.youtube.com/iframe_api")!)
        let body = String(decoding: data, as: UTF8.self)
        guard let m = body.firstMatch(of: #/\\?/s\\?/player\\?/([0-9a-zA-Z_-]{8,})\\?//#) else {
            throw MusicError.unavailable("找不到播放器版本")
        }
        return String(m.1)
    }

    /// A player worked out: from disk, else from its script.
    private static func load(_ version: String) async throws -> Prepared {
        let file = cacheDirectory.appending(path: "\(version).js")
        var prepared: String?
        var sts = 0
        if let text = try? String(contentsOf: file, encoding: .utf8),
           let newline = text.firstIndex(of: "\n"),
           let n = Int(text[..<newline].replacingOccurrences(of: "// sts:", with: "")) {
            prepared = String(text[text.index(after: newline)...])
            sts = n
        }
        if prepared == nil {
            let url = URL(string: "https://www.youtube.com/s/player/\(version)/player_ias.vflset/en_US/base.js")!
            let (data, _) = try await InnerTube.session.data(from: url)
            let js = String(decoding: data, as: UTF8.self)
            guard let m = js.firstMatch(of: #/(?:signatureTimestamp|sts):(\d{5})/#), let n = Int(m.1) else {
                throw MusicError.unavailable("播放器里没有 signatureTimestamp")
            }
            sts = n
            let p = try preprocess(js)
            prepared = p
            try? "// sts:\(n)\n\(p)".write(to: file, atomically: true, encoding: .utf8)
        }
        guard let prepared else { throw MusicError.unavailable("播放器准备失败") }

        // As the solver's own getFromPrepared runs it: the player's code,
        // which leaves its two functions in _result.
        let context = JSContext()!
        var thrown: String?
        context.exceptionHandler = { _, e in thrown = e?.toString() }
        let ok = context.evaluateScript("var _result = {n: null, sig: null};\n(function (_result) {\n\(prepared)\n})(_result);\n!!(_result.n && _result.sig)")
        guard thrown == nil, ok?.toBool() == true, let result = context.objectForKeyedSubscript("_result") else {
            try? FileManager.default.removeItem(at: file)
            throw MusicError.unavailable("解码函数没找到\(thrown.map { "：\($0)" } ?? "")")
        }
        return Prepared(version: version, sts: sts, context: context, result: result)
    }

    /// Has the solver find the player's functions, and cut the player's code
    /// down to them.
    private static func preprocess(_ player: String) throws -> String {
        guard let dir = scriptsDirectory,
              let lib = try? String(contentsOf: dir.appending(path: "yt.solver.lib.min.js"), encoding: .utf8),
              let core = try? String(contentsOf: dir.appending(path: "yt.solver.core.js"), encoding: .utf8)
        else { throw MusicError.unavailable("缺少解码脚本") }
        let context = JSContext()!
        var thrown: String?
        context.exceptionHandler = { _, e in thrown = e?.toString() }
        context.setObject(player, forKeyedSubscript: "_player" as NSString)
        // The solver's core asks for its two libraries by require(), or, in
        // older builds, finds them as globals: both are given.
        let shim = """
            var meriyah = (lib.lib || lib).meriyah, astring = (lib.lib || lib).astring;
            function require(name) {
              var found = (lib.lib || lib)[name];
              if (!found) { throw 'Missing library: ' + name; }
              return found;
            }
            if (typeof structuredClone !== 'function') {
              var structuredClone = function (x) { return JSON.parse(JSON.stringify(x)); };
            }
            """
        let out = context.evaluateScript(lib + "\n" + shim + "\n" + core + """

            var _main = typeof jsc === 'function' ? jsc : jsc.default;
            var _out = _main({type: 'player', player: _player, requests: [], output_preprocessed: true});
            _out.preprocessed_player
            """)
        guard thrown == nil, let s = out?.toString(), !s.isEmpty, s != "undefined" else {
            throw MusicError.unavailable("解码脚本出错\(thrown.map { "：\($0)" } ?? "")")
        }
        return s
    }
}
