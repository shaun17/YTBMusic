#if DEBUG
import AVFoundation
import Foundation
import UIKit

/// Takes the app to a scene named at launch, to look at it without
/// tapping there: `-scene play:<videoId>`, `lyrics:<videoId>`,
/// `queue:<videoId>`, `search:<query>`, `artist:<id>`, `album:<id>`,
/// `playlist:<id>`, `channel:<mood or genre>`, `tab:library`, `tab:cached`,
/// `tab:settings`, `charts:US,JP`, `login:google`, `offline:<videoId>`,
/// `playtest:<country>`, `skiptest:<country>`, `sources:<country>`,
/// `interrupttest:<videoId>`, `deadtest:<country>`, `energytest:<seconds>`,
/// `breaktest:<load, mid, offline, down, crowd, refused or audio>`.
/// Playback is muted.
@MainActor
enum DebugScene {
    private static func interruptions(_ player: Player, _ track: Track) async {
        func tell(_ type: AVAudioSession.InterruptionType, _ options: AVAudioSession.InterruptionOptions? = nil) {
            var info: [String: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
            if let options { info[AVAudioSessionInterruptionOptionKey] = options.rawValue }
            NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), userInfo: info)
        }
        func plays(within seconds: Double) async -> Bool {
            for _ in 0..<Int(seconds * 10) {
                if player.isPlaying { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return player.isPlaying
        }
        let ways: [(String, pausedBefore: Bool, stopsFirst: Bool, end: AVAudioSession.InterruptionOptions?, goesOn: Bool)] = [
            ("ended, says to resume", false, false, .shouldResume, true),
            ("ended, player stopped before the word came", false, true, .shouldResume, true),
            ("ended, says nothing of resuming", false, false, [], true),
            ("never said to have ended", false, false, nil, true),
            ("paused by hand before", true, false, .shouldResume, false),
        ]
        for way in ways {
            player.play([track])
            for _ in 0..<100 where player.position < 0.3 { try? await Task.sleep(for: .milliseconds(100)) }
            if way.pausedBefore { player.pause() }
            if way.stopsFirst {
                player.debugCutOff()
                try? await Task.sleep(for: .milliseconds(200))
            }
            tell(.began)
            player.debugCutOff()
            try? await Task.sleep(for: .milliseconds(600))
            let cutOff = !player.isPlaying
            if let end = way.end { tell(.ended, end) }
            let wentOn = await plays(within: way.goesOn && way.end == nil ? 5 : 1)
            print("[interrupttest] \(cutOff && wentOn == way.goesOn ? "GREEN" : "RED  ") \(way.0): cut off \(cutOff), went on \(wentOn)")
        }
        player.pause()
        print("[interrupttest] done")
    }

    /// A queue of songs not cached, played on after what plays them has
    /// broken in the background: how many it passes over by itself.
    private static func breakages(_ player: Player, _ country: String) async {
        let args = ProcessInfo.processInfo.arguments
        let index = AudioCacheIndex.shared
        while !index.isLoaded { try? await Task.sleep(for: .milliseconds(200)) }
        guard let chart = try? await YTMusic.charts(in: country).first,
              let page = try? await YTMusic.playlist(chart.id) else { print("[deadtest] no chart"); return }
        // Others for each way: a song played gets cached, and needs no server.
        var fresh = page.tracks.filter { !$0.unplayable && !index.isCached($0.id) }[...]
        func heard(within seconds: Double) async -> Bool {
            for _ in 0..<Int(seconds * 10) {
                if player.isPlaying, player.position > 0.5 { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        /// Plays the queue from its first song, breaks it, does what a
        /// listener does next, and sees which song is heard, if any.
        func run(_ name: String, paused: Bool = true, plays: Bool, passes: ClosedRange<Int>, _ breaks: () async -> Void, then: (at: Double, does: () -> Void)) async {
            let tracks = Array(fresh.prefix(9))
            fresh = fresh.dropFirst(9)
            player.play(tracks)
            guard await heard(within: 15) else { print("[deadtest] RED   \(name): never started, \(tracks.count) songs"); return }
            if paused { player.pause() }
            await breaks()
            then.does()
            let asked = player.index
            var at = [asked]
            var note: String?
            let start = Date.now
            while Date.now.timeIntervalSince(start) < 14 {
                if at.last != player.index { at.append(player.index) }
                note = player.errorMessage ?? note
                try? await Task.sleep(for: .milliseconds(50))
                if player.isPlaying, player.position > (at.count == 1 ? then.at : 0) + 1 { break }
            }
            let ok = player.isPlaying == plays && passes.contains(player.index - asked) && (!plays || player.position > then.at)
            print("[deadtest] \(ok ? "GREEN" : "RED  ") \(name): asked \(asked), went through \(at), playing \(player.isPlaying) at \(Int(player.position))s, note \(note ?? "-")")
        }
        let next = (at: 0.0, does: { player.next(); player.resume() })
        if args.contains("-real") {
            // Broken by the system itself: put in the background and back by
            // whoever runs this.
            await run("suspended for real", plays: true, passes: 0...0, {
                print("[deadtest] ready to be suspended")
                for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification).map({ _ in () }) { break }
            }, then: next)
        } else {
            await run("server gone, next", plays: true, passes: 0...0, { LocalAudioServer.shared.debugLose() }, then: next)
            await run("server gone, play", plays: true, passes: 0...0, { LocalAudioServer.shared.debugLose() }, then: (120, { player.seek(to: 120); player.resume() }))
            await run("cut off by a video, server gone, back in the app", paused: false, plays: true, passes: 0...0, {
                NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                                userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
                player.debugCutOff()
                LocalAudioServer.shared.debugLose()
                try? await Task.sleep(for: .milliseconds(500))
            }, then: (0, { player.cameBack() }))
            await run("no song's audio comes", plays: false, passes: 0...0, { DebugFaults.refuseAudio(true) }, then: next)
            DebugFaults.refuseAudio(false)
            await run("network gone a second, next", plays: true, passes: 0...0, {
                AppNetwork.shared.debugPath(false)
                Task { try? await Task.sleep(for: .seconds(1)); AppNetwork.shared.debugPath(true) }
            }, then: next)
            await run("media services reset, play", plays: true, passes: 0...0, {
                NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
            }, then: (0, { player.resume() }))
        }
        player.pause()
        print("[deadtest] done")
    }

    /// Trouble that passes, and some that doesn't, as a song loads or a
    /// minute into it: it is to be stayed with, and go on where it was. Only
    /// a song that can't be played, or no network for long with a cached one
    /// to play, may change it. `-patience <seconds>` hurries the long ones.
    private static func troubles(_ player: Player, _ which: String) async {
        let index = AudioCacheIndex.shared, network = AppNetwork.shared
        while !index.isLoaded { try? await Task.sleep(for: .milliseconds(100)) }
        guard let chart = try? await YTMusic.charts(in: "US").first,
              let page = try? await YTMusic.playlist(chart.id) else { print("[breaktest] no chart"); return }
        var fresh = page.tracks.filter { !$0.unplayable && !index.isCached($0.id) && ($0.duration ?? 0) > 120 }[...]
        // Its own requests would meet the faults meant for the song's.
        let autoplay = player.autoplay
        player.autoplay = false
        func three() -> [Track] {
            defer { fresh = fresh.dropFirst(3) }
            return Array(fresh.prefix(3))
        }
        func waits(_ seconds: Double, for done: () -> Bool) async -> Bool {
            let start = Date.now
            while Date.now.timeIntervalSince(start) < seconds {
                if done() { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return done()
        }
        func heard(_ i: Int, past t: Double) -> Bool {
            player.index == i && player.isPlaying && !player.isBuffering && player.position > t
        }
        func heal() {
            DebugFaults.breakAudio(.none)
            DebugFaults.refusePlayer(0, times: 0)
            DebugFaults.arm(requests: 0, probes: 0)
            if !network.systemOnline { network.debugPath(true) }
        }
        /// Sees whether it comes to what it should, by way of which songs.
        func see(_ name: String, within seconds: Double, through songs: [Int], _ done: @escaping () -> Bool) async {
            let start = Date.now
            var went = [player.index], silent = 0.0, last = start
            let ok = await waits(seconds) {
                if went.last != player.index { went.append(player.index) }
                if !player.isPlaying || player.isBuffering { silent += Date.now.timeIntervalSince(last) }
                last = .now
                return done()
            }
            print("[breaktest] \(ok && went == songs ? "GREEN" : "RED  ") \(name): songs \(went), at \(Int(player.position))s after \(String(format: "%.1f", Date.now.timeIntervalSince(start)))s, \(String(format: "%.1f", silent))s silent, playing \(player.isPlaying), note \(player.errorMessage ?? "-")")
        }
        /// The first song heard, then the second asked for in a bad moment.
        func asks(_ tracks: [Track], _ breaks: () -> Void) async {
            player.play(tracks)
            _ = await waits(15) { heard(0, past: 0.3) }
            breaks()
            player.next()
        }
        /// Heard from shortly before where its bytes stop coming.
        func nears(_ tracks: [Track], _ fault: DebugFaults.AudioFault) async {
            DebugFaults.breakAudio(fault)
            player.play(tracks)
            _ = await waits(15) { heard(0, past: 0.3) }
            player.seek(to: 52)
        }
        func after(_ seconds: Double, _ f: @escaping @MainActor () -> Void) {
            Task { try? await Task.sleep(for: .seconds(seconds)); f() }
        }
        // For a while: it is not to start waiting again by itself.
        var since: Date?
        func stopped() -> Bool {
            guard !player.isPlaying, !player.isBuffering else { since = nil; return false }
            since = since ?? .now
            return Date.now.timeIntervalSince(since!) > 2
        }
        switch which {
        case "load":
            await asks(three()) { DebugFaults.refusePlayer(500, times: 2) }
            await see("address answers 500 twice", within: 12, through: [1]) { heard(1, past: 0.5) }
            await asks(three()) { DebugFaults.refusePlayer(429, times: 1) }
            await see("address answers 429 once", within: 12, through: [1]) { heard(1, past: 0.5) }
            await asks(three()) { DebugFaults.arm(requests: 3, probes: 0) }
            await see("address times out three times, network fine", within: 12, through: [1]) { heard(1, past: 0.5) }
            var tracks = three()
            tracks[1] = Track(id: "neverPlay01", title: "放不了的歌")
            await asks(tracks) {}
            await see("song that can't be played", within: 12, through: [1, 2]) { heard(2, past: 0.5) }
            await asks(three()) { DebugFaults.refusePlayer(503, times: 99) }
            await see("address answers 503 for good", within: Patience.total + 12, through: [1], stopped)
            heal()
            player.resume()
            await see("then played by hand", within: 12, through: [1]) { heard(1, past: 0.5) }
        case "mid":
            await nears(three(), .status(403))
            DebugFaults.refusePlayer(500, times: 1)
            after(1) { DebugFaults.breakAudio(.none) }
            await see("bytes refused with 403, a new address answers 500 once", within: 30, through: [0]) { heard(0, past: 67) }
            await nears(three(), .status(500))
            after(10) { DebugFaults.breakAudio(.none) }
            await see("bytes answer 500 for 10 s", within: 40, through: [0]) { heard(0, past: 67) }
            await nears(three(), .lost)
            network.debugPath(false)
            after(12) { heal() }
            await see("no network for 12 s", within: 40, through: [0]) { heard(0, past: 67) }
        case "offline":
            var tracks = three()
            if let cached = index.tracks.first {
                tracks[1] = cached
            } else {
                player.play([tracks[1]])
                _ = await waits(60) { index.isCached(tracks[1].id) }
            }
            print("[breaktest] next song cached: \(index.isCached(tracks[1].id))")
            await nears(tracks, .lost)
            network.debugPath(false)
            await see("no network for good, next song cached", within: Patience.total + 25, through: [0, 1]) { heard(1, past: 0.5) }
            heal()
            tracks = three()
            await nears(tracks, .lost)
            network.debugPath(false)
            await see("no network for good, nothing cached", within: Patience.total + 25, through: [0]) { stopped() && player.position > 55 }
            heal()
            player.resume()
            await see("then played by hand", within: 25, through: [0]) { heard(0, past: 67) }
        case "crowd":
            // A dozen songs on, the downloads done with are let go: not the
            // one the player still reads, nothing coming in for it.
            func crowd() { for i in 0..<13 { _ = AudioDownload.shared("idle\(i)") } }
            let tracks = three()
            player.play(tracks)
            // Long enough for the next song's start to be fetched ahead.
            _ = await waits(20) { heard(0, past: 10) }
            player.next()
            _ = await waits(15) { heard(1, past: 2) }
            print("[breaktest] all on disk: \(AudioCache.bestComplete(tracks[1].id) != nil)")
            crowd()
            await see("others let go, only the song's start on disk", within: 90, through: [1]) { player.index != 1 || heard(1, past: 62) }
        case "refused":
            // Its reads find nothing: taken for its end by AVPlayer.
            let tracks = three()
            player.play(tracks)
            _ = await waits(20) { heard(0, past: 10) }
            player.next()
            _ = await waits(15) { heard(1, past: 2) }
            AudioCache.remove(tracks[1].id)
            await see("taken out of the cache as it plays", within: 90, through: [1]) { player.index != 1 || heard(1, past: 33) }
        case "audio":
            // As a phone logged it: the item fails for the system's audio
            // breaking down, and the one after it at once, before the system
            // says that it is back.
            for told in [true, false] {
                player.play(three())
                _ = await waits(15) { heard(0, past: 0.3) }
                player.seek(to: 20)
                _ = await waits(15) { heard(0, past: 21) }
                player.debugFail(NSError(domain: AVFoundationErrorDomain, code: AVError.Code.mediaServicesWereReset.rawValue))
                _ = await waits(5) { player.debugHasItem }
                player.debugFail(NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue,
                                         userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -19221)]))
                if told {
                    after(1) { NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil) }
                }
                await see("system's audio broke down, \(told ? "said to be back" : "nothing said")", within: 15, through: [0]) { heard(0, past: 23) }
            }
        default:
            await nears(three(), .status(500))
            await see("bytes answer 500 for good", within: Patience.total * 2 + 45, through: [0]) { stopped() && player.position > 55 }
            heal()
            player.resume()
            await see("then played by hand", within: 25, through: [0]) { heard(0, past: 67) }
        }
        heal()
        player.pause()
        player.autoplay = autoplay
        print("[breaktest] done")
    }

    /// What the system has on this process's account so far: CPU seconds,
    /// GPU seconds, times it woke the CPU, joules.
    private static func account() -> (cpu: Double, gpu: Double, wakeups: Double, joules: Double) {
        var info = task_power_info_v2_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_v2_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0, 0, 0) }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let tick = Double(base.numer) / Double(base.denom) / 1e9
        let cpu = info.cpu_energy
        return (Double(cpu.total_user + cpu.total_system) * tick, Double(info.gpu_energy.task_gpu_utilisation) / 1e9,
                Double(cpu.task_interrupt_wakeups), Double(info.task_energy) / 1e9)
    }

    private static func energy(_ router: Router, _ player: Player, _ seconds: Double) async {
        var lines = ""
        func say(_ line: String) {
            print("[energytest] \(line)")
            lines += line + "\n"
            try? lines.write(to: .documentsDirectory.appending(path: "energy.log"), atomically: true, encoding: .utf8)
        }
        func measure(_ name: String) async {
            try? await Task.sleep(for: .seconds(2.5))
            let (before, start, at) = (account(), ContinuousClock.now, player.position)
            try? await Task.sleep(for: .seconds(seconds))
            let (after, took) = (account(), (ContinuousClock.now - start) / .seconds(1))
            say(String(format: "%@: cpu %.1f%%, gpu %.1f%%, wakeups %.0f/s, %.0f mW, played %.1fs", name,
                       (after.cpu - before.cpu) / took * 100, (after.gpu - before.gpu) / took * 100,
                       (after.wakeups - before.wakeups) / took, (after.joules - before.joules) / took * 1000, player.position - at))
        }
        // The launch's own work, till it is over with: at least this long.
        let start = ContinuousClock.now
        var last = account()
        for i in 1...6 {
            try? await Task.sleep(for: .seconds(3))
            let now = account()
            say(String(format: "launch, by %.0fs: cpu %.1fs, %.0f mJ", (ContinuousClock.now - start) / .seconds(1), now.cpu, now.joules * 1000))
            if i >= 3, now.cpu - last.cpu < 0.15 { break }
            last = now
        }
        await measure("paused, home")
        player.resume()
        for _ in 0..<50 where player.isBuffering || player.position == 0 { try? await Task.sleep(for: .milliseconds(200)) }
        await measure("playing, home")
        for (name, panel) in [("cover", NowPlayingView.Panel.artwork), ("lyrics", .lyrics), ("queue", .queue)] {
            router.playerPanel = panel
            router.showsPlayer = true
            await measure("playing, \(name)")
            router.showsPlayer = false
            try? await Task.sleep(for: .seconds(1))
        }
        router.showsPlayer = true
        try? await Task.sleep(for: .seconds(1))
        say("to the background")
        for _ in 0..<60 where UIApplication.shared.applicationState != .background { try? await Task.sleep(for: .milliseconds(250)) }
        await measure("playing, in the \(UIApplication.shared.applicationState == .background ? "background" : "foreground still")")
        player.pause()
        say("done")
    }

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
        case "interrupttest":
            // `interrupttest:<videoId>`: the song cut off as another app's
            // video cuts it off, which then ends in each of the ways one
            // does: whether the song goes on. Told by hand, since the
            // simulator tells no app of another's sound.
            Task { await interruptions(player, Track(id: value, title: "…")) }
        case "energytest":
            // `energytest:<seconds>`: what the queue costs to play, on each
            // screen and in the background, that many seconds each.
            Task { await energy(router, player, Double(value) ?? 6) }
        case "deadtest":
            // `deadtest:<country>`: songs of its first chart not cached,
            // played on once the local server is gone or no audio comes.
            // With `-real`, after the app was really suspended.
            Task { await breakages(player, value) }
        case "breaktest":
            // `breaktest:load`, `mid`, `offline`, `down`, `crowd`, `refused`
            // or `audio`: songs of the US's first chart not cached, in
            // trouble as they load, a minute in, with no network for good,
            // with no server, a dozen songs on, with what is left of them
            // refused, and as the system's audio breaks down.
            Task { await troubles(player, value) }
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
