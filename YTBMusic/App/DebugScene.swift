#if DEBUG
import Foundation
import UIKit

/// Takes the app to a scene named at launch, to look at it without
/// tapping there: `-scene play:<videoId>`, `lyrics:<videoId>`,
/// `queue:<videoId>`, `search:<query>`, `artist:<id>`, `album:<id>`,
/// `playlist:<id>`, `channel:<mood or genre>`, `tab:library`, `tab:cached`,
/// `tab:settings`, `charts:US,JP`, `login:google`, `offline:<videoId>`,
/// `playtest:<country>`, `skiptest:<country>`, `sources:<country>`.
/// Playback is muted.
@MainActor
enum DebugScene {
    static func run(router: Router, player: Player) {
        let args = ProcessInfo.processInfo.arguments
        // `-snap <seconds>`: the app's own window, without whatever the
        // system lays over it, as Documents/snap.png.
        if let j = args.firstIndex(of: "-snap"), j + 1 < args.count, let s = Double(args[j + 1]) {
            Task {
                try? await Task.sleep(for: .seconds(s))
                snapshot()
            }
        }
        guard let i = args.firstIndex(of: "-scene"), i + 1 < args.count else { return }
        let parts = args[i + 1].split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let (name, value) = (parts[0], parts[1])
        player.debugMute()
        switch name {
        case "play", "lyrics", "queue":
            player.startRadio(from: Track(id: value, title: "…"))
            router.playerPanel = name == "lyrics" ? .lyrics : name == "queue" ? .queue : .artwork
            Task {
                try? await Task.sleep(for: .seconds(1))
                router.showsPlayer = true
                // `-seek <seconds>`, negative from the end: to see seeking
                // and the move to the next song.
                if let j = args.firstIndex(of: "-seek"), j + 1 < args.count, let s = Double(args[j + 1]) {
                    try? await Task.sleep(for: .seconds(6))
                    player.seek(to: s < 0 ? player.duration + s : s)
                }
            }
        case "mini":
            // Plays without opening the full player: the small one, loading.
            player.startRadio(from: Track(id: value, title: "…"))
        case "tab":
            router.tab = value == "library" || value == "cached" ? .library : value == "search" ? .search : .home
            router.showsSettings = value == "settings"
            if value == "cached" {
                router.libraryPath.append(LibraryRoute.cached)
                // What the cache lists, once the untitled have been described.
                Task {
                    try? await Task.sleep(for: .seconds(10))
                    let index = AudioCacheIndex.shared
                    print("[cached] listed \(index.tracks.count), untitled \(index.untitledCount), first \(index.tracks.prefix(3).map(\.title))")
                }
            }
        case "offline":
            // `offline:<videoId>`: the song played till it is all on disk,
            // then, offline by the switch, queued between two never played:
            // what plays, what is passed over, and where the queue ends.
            Task {
                let network = AppNetwork.shared, index = AudioCacheIndex.shared
                network.manualOffline = false
                while !index.isLoaded { try? await Task.sleep(for: .milliseconds(200)) }
                if !index.isCached(value) {
                    player.startRadio(from: Track(id: value, title: "…"))
                    for _ in 0..<90 where !index.isCached(value) { try? await Task.sleep(for: .seconds(1)) }
                }
                let cached = index.entries[value]
                print("[offline] cached \(value): \(cached != nil), title \(cached?.track?.title ?? "-"), listed \(index.tracks.count), untitled \(index.untitledCount), \(index.totalBytes) bytes")
                network.manualOffline = true
                let never = [Track(id: "neverPlay01", title: "未缓存一"), Track(id: "neverPlay02", title: "未缓存二")]
                let queue = [never[0], cached?.track ?? Track(id: value, title: "…"), never[1]]
                print("[offline] can play: \(queue.map { "\($0.title)=\(player.canPlay($0))" }.joined(separator: ", "))")
                player.play(queue)
                try? await Task.sleep(for: .seconds(4))
                print("[offline] playing \(player.current?.title ?? "-") at \(player.index), playing \(player.isPlaying), position \(Int(player.position))s, hasNext \(player.hasNext)")
                player.next()
                try? await Task.sleep(for: .seconds(1))
                print("[offline] after next: \(player.current?.title ?? "-") at \(player.index), playing \(player.isPlaying), note \(player.errorMessage ?? "-")")
                player.play([never[1]])
                print("[offline] only uncached: queue \(player.queue.count), note \(player.errorMessage ?? "-")")
                network.manualOffline = false
                print("[offline] done, online again: \(!network.isOffline)")
            }
        case "channel":
            // `channel:<name>`: a mood or a genre, played as a channel.
            Task {
                let groups = (try? await YTMusic.channelGroups()) ?? []
                if let c = groups.flatMap(\.channels).first(where: { $0.title == value }) { player.startChannel(c) }
            }
        case "playtest":
            // `playtest:<country>`: the songs of its first chart not cached,
            // played one by one: which are heard, and how the network was
            // judged when one was not.
            Task {
                let network = AppNetwork.shared
                let index = AudioCacheIndex.shared
                while !index.isLoaded { try? await Task.sleep(for: .milliseconds(200)) }
                let candidates: [Track]
                if value == "queue" {
                    candidates = Array(player.queue.dropFirst(player.index)) + player.queue.prefix(player.index)
                } else {
                    guard let chart = try? await YTMusic.charts(in: value).first,
                          let page = try? await YTMusic.playlist(chart.id) else { print("[playtest] no chart"); return }
                    candidates = page.tracks
                }
                let count = UserDefaults.standard.integer(forKey: "playCount")
                let tracks = candidates.filter { !$0.unplayable && !index.isCached($0.id) }.prefix(count > 0 ? count : 12)
                print("[playtest] signed=\(Auth.shared.isSignedIn) quality=\(player.quality.rawValue) uncached=\(tracks.count)")
                var heard = 0
                for t in tracks {
                    player.errorMessage = nil
                    let start = Date.now
                    player.play([t])
                    var result = "timeout"
                    while Date.now.timeIntervalSince(start) < 20 {
                        if player.current?.id == t.id, player.position > 0.5 { result = "ok"; heard += 1; break }
                        if let e = player.errorMessage { result = "error: \(e)"; break }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    let ms = Int(Date.now.timeIntervalSince(start) * 1000)
                    print("[playtest] \(t.id) \(result) \(ms)ms canPlay=\(player.canPlay(t)) offline=\(network.isOffline) system=\(network.systemOnline) unreachable=\(network.unreachable) manual=\(network.manualOffline) \(t.title)")
                }
                player.pause()
                print("[playtest] done \(heard)/\(tracks.count) heard")
            }
        case "skiptest":
            // `skiptest:<country>`: its first chart's songs not cached, as a
            // queue started in a bad moment on a good network (a request
            // timing out, the probe after it failing): none should be
            // passed over. With `-probesLost 2`, a network that goes
            // nowhere: it should be found so.
            Task {
                let network = AppNetwork.shared
                let index = AudioCacheIndex.shared
                while !index.isLoaded { try? await Task.sleep(for: .milliseconds(200)) }
                guard let chart = try? await YTMusic.charts(in: value).first,
                      let page = try? await YTMusic.playlist(chart.id) else { print("[skiptest] no chart"); return }
                let tracks = Array(page.tracks.filter { !$0.unplayable && !index.isCached($0.id) }.prefix(12))
                // Chosen while another plays, as a listener does.
                if let playing = index.tracks.first {
                    player.play([playing])
                    for _ in 0..<40 where player.position < 0.5 { try? await Task.sleep(for: .milliseconds(250)) }
                }
                let lost = args.firstIndex(of: "-probesLost").flatMap { j in j + 1 < args.count ? Int(args[j + 1]) : nil } ?? 1
                DebugFaults.arm(requests: 1, probes: lost)
                player.play(tracks)
                var notes: [String] = []
                var foundGone = false
                let start = Date.now
                while Date.now.timeIntervalSince(start) < 20 {
                    if let e = player.errorMessage, notes.last != e { notes.append(e) }
                    if network.unreachable { foundGone = true }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                let verdict = lost < 2
                    ? (player.index == 0 && player.position > 0.5 && !foundGone ? "GREEN" : "RED")
                    : (foundGone ? "GREEN" : "RED")
                print("[skiptest] \(verdict) probesLost=\(lost) foundGone=\(foundGone) passed over \(player.index) of \(tracks.count), at \(player.current?.title ?? "-") \(Int(player.position))s playing=\(player.isPlaying) offline=\(network.isOffline) unreachable=\(network.unreachable) notes=\(notes)")
            }
        case "sources":
            // `sources:<country>`: two songs of its first chart, played as
            // that playlist, then two of the J-pop channel; once cached, the
            // cached page by what they were played from.
            Task {
                let index = AudioCacheIndex.shared
                while !index.isLoaded { try? await Task.sleep(for: .milliseconds(200)) }
                var played: [String] = []
                @MainActor func playTwo() async {
                    for _ in 0..<2 {
                        for _ in 0..<60 where player.position < 3 { try? await Task.sleep(for: .milliseconds(250)) }
                        if let id = player.current?.id { played.append(id) }
                        print("[sources] played \(player.current?.title ?? "-") from \(player.playingSource?.title ?? "nothing")")
                        player.next()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                if let chart = try? await YTMusic.charts(in: value).first, let page = try? await YTMusic.playlist(chart.id) {
                    player.play(page.tracks, from: PlaySource(kind: .playlist, ref: chart.id, title: chart.title))
                    await playTwo()
                }
                let channels = (try? await YTMusic.channelGroups())?.flatMap(\.channels) ?? []
                if let jpop = channels.first(where: { $0.title == "日本流行音乐" }) {
                    player.startChannel(jpop)
                    while player.playingSource?.kind != .channel { try? await Task.sleep(for: .milliseconds(250)) }
                    await playTwo()
                }
                player.pause()
                // Each fetched to its end meanwhile, listed as it is.
                let waited = Date.now
                while Date.now.timeIntervalSince(waited) < 120, !played.allSatisfy(index.isCached) {
                    try? await Task.sleep(for: .milliseconds(500))
                }
                print("[sources] cached \(played.count(where: index.isCached))/\(played.count) after \(Int(Date.now.timeIntervalSince(waited)))s")
                let categories = index.categories
                for g in categories.groups {
                    print("[sources] \(g.kind.heading): \(g.sources.map { "\($0.source.title) \($0.count)" })")
                }
                print("[sources] unsorted \(categories.tracks(from: nil).count)")
                UserDefaults.standard.set(CachedSongsView.Mode.origins.rawValue, forKey: "cachedSongsMode")
                router.tab = .library
                router.libraryPath.append(LibraryRoute.cached)
                print("[sources] done")
            }
        case "charts":
            // `charts:<codes>`: Home's charts for countries joined by
            // commas, as if chosen in Settings, and what each brings.
            UserDefaults.standard.set(value, forKey: Regions.chartsKey)
            router.showsSettings = true
            Task {
                for country in YTMusic.chartCountries {
                    let titles = (try? await YTMusic.charts(in: country))?.map(\.title) ?? []
                    print("[charts] \(country) \(Regions.name(country)): \(titles.count) \(titles.prefix(3))")
                }
            }
        case "login":
            router.tab = .library
            router.showsLogin = true
        case "solver":
            // The 256 kbps path's unscrambling, on a stream anyone gets
            // scrambled from the web client.
            Task.detached {
                let t0 = Date()
                do {
                    let sts = try await PlayerSolver.shared.signatureTimestamp()
                    let prepared = Date().timeIntervalSince(t0)
                    let resp = try await InnerTube.call("player", ["videoId": value, "contentCheckOk": true, "racyCheckOk": true,
                        "playbackContext": ["contentPlaybackContext": ["signatureTimestamp": sts]]])
                    guard let f = resp["streamingData", "adaptiveFormats"].array.first(where: { $0["itag"].number == 140 }) else {
                        print("[solver] no 140: \(resp["playabilityStatus", "status"].str)")
                        return
                    }
                    let url = try await PlayerSolver.shared.streamURL(f)
                    var req = URLRequest(url: url)
                    req.setValue("bytes=0-1048575", forHTTPHeaderField: "Range")
                    let t1 = Date()
                    let (data, r) = try await AudioDownload.session.data(for: req)
                    print("[solver] sts=\(sts) prepared \(String(format: "%.1f", prepared))s cipher=\(f["signatureCipher"].exists) fetch \((r as? HTTPURLResponse)?.statusCode ?? 0) \(data.count)B in \(String(format: "%.2f", Date().timeIntervalSince(t1)))s")
                } catch {
                    print("[solver] error \(error)")
                }
            }
        case "search":
            router.tab = .search
            router.pendingSearch = value
        case "artist":
            router.open(.artist(value))
            // `-mix shuffle` or `-mix radio`: the page's button of that
            // name pressed, what it queued and its next page printed, and
            // the queue shown.
            if let j = args.firstIndex(of: "-mix"), j + 1 < args.count {
                let kind: Mix.Kind = args[j + 1] == "radio" ? .radio : .shuffle
                Task {
                    guard let page = try? await YTMusic.artist(value),
                          let mix = kind == .radio ? page.radio : page.shuffle else {
                        print("[mix] the page names no \(kind)")
                        return
                    }
                    let name = page.artist.name
                    print("[mix] \(name) \(kind): \(mix.playlistID) video=\(mix.videoID ?? "-") params=\(mix.params ?? "-")")
                    player.startMix(mix, of: name)
                    try? await Task.sleep(for: .seconds(4))
                    let theirs = player.queue.filter { $0.artists.contains { $0.name == name } }.count
                    print("[mix] queued \(player.queue.count), \(theirs) theirs; first \(player.current?.title ?? "-"); station \(player.playingStation.map { "\($0.label) · \($0.name)" } ?? "-")")
                    if let first = try? await YTMusic.mix(mix), let token = first.next,
                       let more = try? await YTMusic.mix(mix, token: token) {
                        print("[mix] next page \(more.tracks.count), \(more.tracks.filter { $0.artists.contains { $0.name == name } }.count) theirs, more after: \(more.next != nil)")
                    }
                    router.playerPanel = .queue
                    router.showsPlayer = true
                }
            }
        case "album":
            router.open(.album(value))
            if args.contains("-autoplay") {
                Task { if let page = try? await YTMusic.album(value) { player.play(page.tracks) } }
            }
        case "premium":
            // `premium:<id,id…>`, or `premium:queue` for the songs queued:
            // each step of the 256 kbps path, printed.
            let ids = value == "queue"
                ? Array(player.queue.dropFirst(max(player.index, 0)).prefix(3).map(\.id))
                : value.split(separator: ",").map(String.init)
            Task.detached { await premiumReport(ids) }
        case "playlist":
            router.open(.playlist(value))
        case "watch":
            // `watch:<recent|artist|saved>`, or `watch:play=<album ID>`:
            // the phone's answer to the watch, as the watch would get it.
            Task {
                let request: WatchRequest = value.hasPrefix("play=")
                    ? .play(albumID: String(value.dropFirst(5)))
                    : .shelf(WatchShelf.Kind(rawValue: value) ?? .recent)
                // A song first, for the playing artist's albums.
                if case .shelf(.artist) = request, player.current == nil {
                    player.startRadio(from: Track(id: "7iPbiDqlYMc", title: "…"))
                    try? await Task.sleep(for: .seconds(4))
                }
                let data = await WatchService.answer(try! JSONEncoder().encode(request))
                let reply = try? JSONDecoder().decode(WatchReply.self, from: data)
                print("[watch] \(value): \(data.count) bytes, error=\(reply?.error ?? "-")")
                if let shelf = reply?.shelf {
                    print("[watch] \(shelf.title): \(shelf.albums.count) albums, note=\(shelf.note ?? "-")")
                    for a in shelf.albums.prefix(6) { print("[watch]   \(a.title) | \(a.subtitle) | \(a.artwork?.absoluteString.prefix(60) ?? "-")") }
                }
                if case .play = request {
                    try? await Task.sleep(for: .seconds(3))
                    print("[watch] playing \(player.current?.title ?? "-"), queue \(player.queue.count), recent first \(RecentAlbums.shared.entries.first?.title ?? "-")")
                }
            }
        default:
            break
        }
    }

    static func snapshot() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first
        else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let url = URL.documentsDirectory.appending(path: "snap.png")
        try? image.pngData()?.write(to: url)
        print("[snap] \(url.path)")
    }

    // MARK: 256 kbps

    /// Printed, and kept in Documents/premium.log to be read off a device.
    private nonisolated static func log(_ s: String) {
        print("[premium] " + s)
        let url = URL.documentsDirectory.appending(path: "premium.log")
        let line = Data("\(Date().formatted(.iso8601)) \(s)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
            try? h.close()
        } else {
            try? line.write(to: url)
        }
    }

    nonisolated static func premiumReport(_ ids: [String], fellBack: String? = nil) async {
        if let fellBack { log("fell back to 128k: \(fellBack)") }
        let account = (try? await YTMusic.account()) ?? nil
        log("signedIn=\(Auth.shared.isSignedIn) account=\(account != nil) ids=\(ids)")
        let sts: Int
        do {
            sts = try await PlayerSolver.shared.signatureTimestamp()
            log("sts=\(sts)")
        } catch {
            log("solver error: \(error)")
            return
        }
        for id in ids {
            log("== \(id)")
            do {
                let resp = try await InnerTube.call("player", [
                    "videoId": id, "contentCheckOk": true, "racyCheckOk": true,
                    "playbackContext": ["contentPlaybackContext": ["signatureTimestamp": sts]],
                ])
                await describe("remix", resp)
            } catch { log("remix error: \(error)") }
        }
        log("done")
    }

    /// What a player response offers in audio, and whether its best
    /// streams serve: at the start, and halfway in.
    private nonisolated static func describe(_ label: String, _ resp: JNode) async {
        let ps = resp["playabilityStatus"]
        let loggedOut = resp["responseContext", "mainAppWebResponseContext", "loggedOut"]
        log("\(label): status=\(ps["status"].str) reason=\(ps["reason"].str) loggedOut=\(loggedOut.exists ? String(loggedOut.bool) : "?") sabrOnly=\(resp["streamingData", "serverAbrStreamingUrl"].exists)")
        // Who YouTube took the request to be: signed in, and shown ads.
        var tracking: [String] = []
        for service in resp["responseContext", "serviceTrackingParams"].array {
            for p in service["params"].array where ["logged_in", "yt_li", "yt_ad"].contains(p["key"].str) {
                tracking.append("\(p["key"].str)=\(p["value"].str)")
            }
        }
        log("  tracking: \(tracking.joined(separator: " "))")
        let audio = resp["streamingData", "adaptiveFormats"].array.filter { $0["mimeType"].str.hasPrefix("audio/") }
        for f in audio {
            let how = f["url"].exists ? "url" : f["signatureCipher"].exists ? "cipher" : "no-url"
            log("  itag \(Int(f["itag"].number ?? 0)) \(f["mimeType"].str) \(Int((f["bitrate"].number ?? 0) / 1000))k \(f["audioQuality"].str) \(how)\(f["isDrc"].bool ? " drc" : "")")
        }
        for itag in [141, 774] {
            guard let f = audio.first(where: { $0["itag"].number == Double(itag) }),
                  f["url"].exists || f["signatureCipher"].exists else { continue }
            do {
                let url = try await PlayerSolver.shared.streamURL(f)
                let size = f["contentLength"].string.flatMap { Int64($0) } ?? 0
                for start in [Int64(0), size / 2] where start == 0 || size > 0 {
                    var req = URLRequest(url: url)
                    req.setValue("bytes=\(start)-\(start + 262_143)", forHTTPHeaderField: "Range")
                    let t = Date()
                    let (data, r) = try await AudioDownload.session.data(for: req)
                    log("  \(itag) @\(start): http \((r as? HTTPURLResponse)?.statusCode ?? 0) \(data.count)B \(String(format: "%.2f", Date().timeIntervalSince(t)))s")
                }
            } catch { log("  \(itag) fetch error: \(error)") }
        }
    }
}
#endif
