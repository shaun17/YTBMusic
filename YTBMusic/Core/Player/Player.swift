import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// The queue and what plays from it. Streams are resolved a track at a
/// time, as it comes up (and the next one ahead of it), because their URLs
/// expire after a few hours.
@MainActor
@Observable
final class Player {
    static let shared = Player()

    enum RepeatMode: String, Codable {
        case off, all, one

        var next: RepeatMode {
            switch self {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        }
    }

    private(set) var queue: [Track] = []
    private(set) var index = 0
    /// Playing, or about to: true while a track loads to play.
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    var repeatMode: RepeatMode = .off {
        didSet { persist() }
    }
    /// The song a radio started from, while the queue is that radio: it
    /// grows as it nears its end.
    private(set) var radioSeed: Track?
    var errorMessage: String?
    var normalizeVolume: Bool = UserDefaults.standard.object(forKey: "normalizeVolume") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(normalizeVolume, forKey: "normalizeVolume")
            applyVolume()
        }
    }

    /// Signed in, songs played here go into the account's history.
    var reportsPlays: Bool = UserDefaults.standard.object(forKey: "reportsPlays") as? Bool ?? true {
        didSet { UserDefaults.standard.set(reportsPlays, forKey: "reportsPlays") }
    }

    /// What to ask for: Premium's 256 kbps where the account has it.
    var quality: AudioQuality = AudioQuality(rawValue: UserDefaults.standard.string(forKey: "audioQuality") ?? "") ?? .high {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "audioQuality") }
    }
    /// Whether the song playing streams at 256 kbps, once it plays.
    private(set) var playingHQ: Bool?
    /// Whether the account turned out to have Premium's streams: nil until
    /// a song says, false once a few in a row came without and none with.
    var hasPremium: Bool? {
        if premiumSeen { return true }
        return noMembership || premiumMisses >= 3 ? false : nil
    }
    private var premiumSeen = false
    /// YouTube said outright the account gets ads, so has no Premium.
    private var noMembership = false
    private var premiumMisses = 0
    /// Why a song came at 128 kbps though 256 was asked for, by song.
    private var premiumIssues: [String: String] = [:]
    /// Why the song playing came at 128 kbps, when 256 was asked for.
    var premiumIssue: String? { current.flatMap { premiumIssues[$0.id] } }
    /// The latest such reason, for Settings.
    private(set) var lastPremiumIssue: String?

    /// Another account, or none: what was learned of the last one goes.
    func accountChanged() {
        premiumSeen = false
        noMembership = false
        premiumMisses = 0
        premiumIssues = [:]
        lastPremiumIssue = nil
        streams = [:]
        if Auth.shared.isSignedIn, quality == .high {
            Task.detached(priority: .utility) { await PlayerSolver.shared.prepare() }
        }
    }

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upcoming: ArraySlice<Track> { queue.indices.contains(index) ? queue[(index + 1)...] : [] }
    var hasNext: Bool { index + 1 < queue.count || repeatMode == .all || radioToken != nil }

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var controlObservation: NSKeyValueObservation?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// The radio's songs being fetched, its first or more of them: one at a time.
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var radioToken: String?
    /// Counts radios started and stopped: a fetch for an older one changes nothing.
    @ObservationIgnored private var radioGeneration = 0
    /// The queue ran out before the radio's next songs came: the first of
    /// them plays when they do.
    @ObservationIgnored private var advancesOnRadio = false
    @ObservationIgnored private var streams: [String: AudioStream] = [:]
    @ObservationIgnored private var currentGain = 0.0
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var isScrubbing = false
    @ObservationIgnored private var failuresInARow = 0
    @ObservationIgnored private var retriedExpired = false
    /// The item whose end was acted on, so its end isn't acted on twice.
    @ObservationIgnored private weak var endedItem: AVPlayerItem?
    @ObservationIgnored private var artworkTrackID: String?
    /// The song whose play was told to YouTube, once per time it starts.
    @ObservationIgnored private var reportedPlay = false
    @ObservationIgnored private var artwork: MPMediaItemArtwork?

    private init() {
        player.automaticallyWaitsToMinimizeStalling = true
        // Songs come from 127.0.0.1, which an AirPlay receiver can't reach:
        // the sound goes to it from here instead.
        player.allowsExternalPlayback = false
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        controlObservation = player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.controlStatusChanged() }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.itemEnded(item) }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo
            let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (info?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated { self?.interrupted(type, options) }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Headphones unplugged: stop rather than play out loud.
            if reason == .oldDeviceUnavailable {
                MainActor.assumeIsolated { self?.pause() }
            }
        }
        setUpRemoteCommands()
        restore()
    }

    // MARK: Queue

    /// Plays tracks from the one at start, in place of what the queue had.
    func play(_ tracks: [Track], at start: Int = 0) {
        let playable = tracks.filter { !$0.unplayable }
        guard !playable.isEmpty else { return }
        let startID = tracks.indices.contains(start) ? tracks[start].id : playable[0].id
        stopRadio()
        queue = playable
        index = playable.firstIndex { $0.id == startID } ?? 0
        load(autoplay: true)
    }

    func shuffle(_ tracks: [Track]) {
        play(tracks.filter { !$0.unplayable }.shuffled())
    }

    /// Plays a radio of songs like track, starting with it.
    func startRadio(from track: Track) {
        stopRadio()
        queue = [track]
        index = 0
        radioSeed = track
        load(autoplay: true)
        let generation = radioGeneration
        radioTask = Task {
            do {
                let (tracks, next) = try await YTMusic.radio(from: track.id)
                guard radioGeneration == generation else { return }
                radioTask = nil
                // The radio knows the seed better than a suggestion did:
                // its length, its album.
                if let fuller = tracks.first(where: { $0.id == track.id }),
                   let i = queue.firstIndex(where: { $0.id == track.id }), queue[i].duration == nil {
                    var t = fuller
                    if t.thumbnail == nil { t.thumbnail = queue[i].thumbnail }
                    queue[i] = t
                    radioSeed = t
                    if i == index {
                        if duration == 0 { duration = t.duration ?? 0 }
                        artworkTrackID = nil
                        updateNowPlaying()
                    }
                }
                let ids = Set(queue.map(\.id))
                queue += tracks.filter { !$0.unplayable && !ids.contains($0.id) }
                radioToken = next
                persist()
                prefetchNext()
            } catch {
                // Another song played instead, which cancelled this one.
                guard radioGeneration == generation else { return }
                radioTask = nil
                errorMessage = "电台加载失败：\(error.localizedDescription)"
            }
        }
    }

    func playNext(_ track: Track) {
        guard current != nil else { return play([track]) }
        queue.removeAll { $0.id == track.id && $0.id != current?.id }
        if let i = queue.firstIndex(where: { $0.id == current?.id }) { index = i }
        queue.insert(track, at: index + 1)
        persist()
    }

    func enqueue(_ track: Track) {
        guard current != nil else { return play([track]) }
        guard !queue.contains(where: { $0.id == track.id }) else { return }
        queue.append(track)
        persist()
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        load(autoplay: true)
    }

    /// Removes upcoming tracks at offsets of `upcoming`.
    func removeUpcoming(at offsets: IndexSet) {
        let absolute = IndexSet(offsets.map { $0 + index + 1 })
        queue.remove(atOffsets: absolute)
        persist()
    }

    func moveUpcoming(from source: IndexSet, to destination: Int) {
        var rest = Array(upcoming)
        rest.move(fromOffsets: source, toOffset: destination)
        queue.replaceSubrange((index + 1)..., with: rest)
        persist()
    }

    func shuffleUpcoming() {
        guard index + 1 < queue.count else { return }
        queue.replaceSubrange((index + 1)..., with: upcoming.shuffled())
        persist()
    }

    // MARK: Transport

    func toggle() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard current != nil else { return }
        activateSession()
        // The next song plays as soon as the radio brings it.
        if advancesOnRadio {
            isPlaying = true
            updateNowPlaying()
            return
        }
        if player.currentItem == nil {
            load(autoplay: true, startAt: position)
            return
        }
        isPlaying = true
        player.play()
        updateNowPlaying()
    }

    func pause() {
        isPlaying = false
        player.pause()
        updateNowPlaying()
        persist()
    }

    func next() {
        advance(auto: false)
    }

    func previous() {
        if position > 3 || index == 0 {
            seek(to: 0)
            return
        }
        index -= 1
        load(autoplay: true)
    }

    func seek(to seconds: TimeInterval) {
        let t = max(0, min(seconds, duration > 0 ? duration - 0.5 : seconds))
        position = t
        if player.currentItem == nil {
            persist()
            return
        }
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
    }

    /// While the progress bar is dragged, ticks don't move it back.
    func scrubbing(_ on: Bool) {
        isScrubbing = on
    }

    private func advance(auto: Bool) {
        if auto, repeatMode == .one {
            endedItem = nil
            seek(to: 0)
            player.play()
            return
        }
        let autoplay = auto || isPlaying || player.currentItem == nil
        if index + 1 < queue.count {
            index += 1
        } else if repeatMode == .all, !queue.isEmpty {
            index = 0
        } else if radioToken != nil {
            // The radio's next songs are on their way: this one shows as
            // loading till they come, rather than as stopped, and the ended
            // item's own pause is not taken for one.
            advancesOnRadio = true
            isLoading = true
            isPlaying = autoplay
            isBuffering = true
            updateNowPlaying()
            extendRadio()
            return
        } else {
            stopAtEnd()
            return
        }
        load(autoplay: autoplay)
    }

    /// The end of the queue: back to the start of the last song, paused.
    private func stopAtEnd() {
        isLoading = false
        player.pause()
        isPlaying = false
        isBuffering = false
        seek(to: 0)
        updateNowPlaying()
    }

    // MARK: Loading

    private func load(autoplay: Bool, startAt: TimeInterval = 0) {
        #if DEBUG
        loadStarted = .now
        #endif
        loadTask?.cancel()
        advancesOnRadio = false
        guard let track = current else {
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            return
        }
        if autoplay { activateSession() }
        statusObservation = nil
        player.replaceCurrentItem(with: nil)
        isLoading = true
        isBuffering = true
        isPlaying = autoplay
        position = startAt
        duration = track.duration ?? 0
        retriedExpired = false
        reportedPlay = false
        errorMessage = nil
        updateNowPlaying()
        persist()
        extendRadioIfNeeded()

        loadTask = Task {
            do {
                var stream = try await stream(for: track.id)
                // Not yet on disk: played as HLS from the local server, out
                // of its download, which starts now.
                if !stream.url.isFileURL, (stream.size ?? 0) > 0,
                   let local = await LocalAudioServer.shared.playlistURL(for: stream.key) {
                    AudioDownload.shared(stream.key).configure(stream)
                    stream.url = local
                }
                #if DEBUG
                print("[timing] \(track.id) stream resolved +\(Self.elapsed(loadStarted))ms")
                #endif
                guard !Task.isCancelled, current?.id == track.id else { return }
                start(stream, autoplay: autoplay, at: startAt)
                failuresInARow = 0
                prefetchNext()
            } catch {
                guard !Task.isCancelled, current?.id == track.id else { return }
                failed(track, error)
            }
        }
    }

    private func start(_ stream: AudioStream, autoplay: Bool, at startAt: TimeInterval) {
        let item = AVPlayerItem(url: stream.url)
        let fromHere = stream.url.isFileURL || stream.url.host == "127.0.0.1"
        item.preferredForwardBufferDuration = 20
        // AVFoundation takes YouTube's fragmented MP4 for twice its length
        // and plays silence after the song: the end is set where it ends.
        if let d = stream.duration, d > 0 {
            // Its length counts the encoder's priming too, a little past
            // the last sample, where AVPlayer would wait for more.
            item.forwardPlaybackEndTime = CMTime(seconds: max(1, d - 0.3), preferredTimescale: 1000)
        }
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let failed = item.status == .failed
            let error = item.error
            Task { @MainActor in
                if failed { self?.itemFailed(item, error) }
            }
        }
        // From disk the bytes keep up with the sound: waiting to judge the
        // network's rate only delays the start. HLS must wait, though, or
        // it never starts its clock.
        player.automaticallyWaitsToMinimizeStalling = !stream.url.isFileURL
        currentGain = stream.gain
        playingHQ = stream.hq
        applyVolume()
        if let d = stream.duration, d > 0 { duration = d }
        player.replaceCurrentItem(with: item)
        isLoading = false
        if startAt > 0 {
            player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if autoplay {
            player.play()
        } else {
            isBuffering = false
        }
        updateNowPlaying()
    }

    private func failed(_ track: Track, _ error: Error) {
        isLoading = false
        isBuffering = false
        failuresInARow += 1
        errorMessage = "《\(track.title)》\(error.localizedDescription)"
        // A song that won't stream is skipped, but not endlessly.
        if isPlaying, failuresInARow < 3, index + 1 < queue.count || radioToken != nil {
            advance(auto: true)
        } else {
            isPlaying = false
            updateNowPlaying()
        }
    }

    /// An item that fails mid-way most often outlived its URL: the stream
    /// is asked for again, once, and goes on where it was.
    private func itemFailed(_ item: AVPlayerItem, _ error: Error?) {
        guard item === player.currentItem, let track = current else { return }
        streams[AudioStream.cacheKey(track.id, hq: false)] = nil
        streams[AudioStream.cacheKey(track.id, hq: true)] = nil
        if !retriedExpired {
            let at = position
            let wasPlaying = isPlaying
            load(autoplay: wasPlaying, startAt: at)
            retriedExpired = true
            return
        }
        failed(track, error ?? MusicError.unavailable(nil))
    }

    /// Where a song streams from: from disk if all of it is there, else
    /// Premium's 256 kbps when wanted and the account has it, else anyone's
    /// 128 kbps.
    private func stream(for id: String) async throws -> AudioStream {
        let wantHQ = quality == .high && Auth.shared.isSignedIn && hasPremium != false
        if quality == .high, Auth.shared.isSignedIn, hasPremium == false {
            premiumIssues[id] = noMembership
                ? Self.noMembershipNote
                : "前几首都没有 256k 音轨，这次打开 app 期间不再尝试"
        }
        if wantHQ {
            if let local = AudioCache.complete(AudioStream.cacheKey(id, hq: true)) { return local }
            if let s = fresh(AudioStream.cacheKey(id, hq: true)) { return s }
            do {
                let s = try await YTMusic.premiumStream(id)
                premiumSeen = true
                premiumMisses = 0
                premiumIssues[id] = nil
                return keep(s)
            } catch YTMusic.PremiumError.noMembership {
                // Asked no more until the account changes, or the app restarts.
                noMembership = true
                premiumFellBack(id, Self.noMembershipNote)
            } catch YTMusic.PremiumError.noStream {
                // Some uploads have no 256 kbps stream even for Premium:
                // it takes a few in a row to say the account has none.
                premiumMisses += 1
                premiumFellBack(id, "YouTube 没给这首 256k 音轨")
            } catch YTMusic.PremiumError.signedOut {
                premiumFellBack(id, "YouTube 没把播放请求当成已登录，请重新登录试试")
            } catch {
                // The player's script changed, or the network: 128 kbps for this one.
                premiumFellBack(id, "取 256k 时出错：\(error.localizedDescription)")
            }
        }
        if let local = AudioCache.complete(AudioStream.cacheKey(id, hq: false)) { return local }
        if let s = fresh(AudioStream.cacheKey(id, hq: false)) { return s }
        return keep(try await YTMusic.stream(id))
    }

    static let noMembershipNote = "这个账号没有 YouTube Music 的 Premium 权益（Premium Lite 不含），只有 128k"

    private func premiumFellBack(_ id: String, _ reason: String) {
        premiumIssues[id] = reason
        lastPremiumIssue = reason
        #if DEBUG
        // What YouTube answered, step by step, into Documents/premium.log.
        if premiumReports < 3 {
            premiumReports += 1
            Task.detached { await DebugScene.premiumReport([id], fellBack: reason) }
        }
        #endif
    }
    #if DEBUG
    @ObservationIgnored private var premiumReports = 0
    #endif

    private func fresh(_ key: String) -> AudioStream? {
        guard let s = streams[key], s.expires.timeIntervalSinceNow > 15 * 60 else { return nil }
        return s
    }

    private func keep(_ s: AudioStream) -> AudioStream {
        streams[s.key] = s
        if streams.count > 40 {
            streams = streams.filter { $0.value.expires.timeIntervalSinceNow > 15 * 60 }
        }
        return s
    }

    /// The next song's stream, and its first minute or so, fetched while
    /// this one plays, once this one is under way; and its cover, so the
    /// players change picture with the title.
    private func prefetchNext() {
        guard index + 1 < queue.count else { return }
        let next = queue[index + 1]
        let id = next.id
        Task {
            try? await Task.sleep(for: .seconds(4))
            // At the sizes MiniPlayer and NowPlayingView show.
            let covers = [120, 200, 900].compactMap { next.artwork($0) }
            Task.detached(priority: .utility) {
                for url in covers { _ = await ImageLoader.shared.image(for: url) }
            }
            guard let s = try? await stream(for: id), !s.url.isFileURL, (s.size ?? 0) > 0 else { return }
            let download = AudioDownload.shared(s.key)
            download.configure(s)
            download.prefetch(chunks: 2)
        }
    }

    private func applyVolume() {
        // Only ever down: louder than YouTube's reference comes down to it,
        // as YouTube does; quieter stays as it is.
        player.volume = normalizeVolume ? Float(min(1, pow(10, currentGain / 20))) : 1
        #if DEBUG
        if debugQuiet { player.volume = 0.001 }
        #endif
    }

    // MARK: Radio

    private func stopRadio() {
        radioGeneration += 1
        radioTask?.cancel()
        radioTask = nil
        radioSeed = nil
        radioToken = nil
        advancesOnRadio = false
    }

    private func extendRadioIfNeeded() {
        if radioToken != nil, queue.count - index <= 5 { extendRadio() }
    }

    /// Asks for the radio's next songs, unless they are being asked for
    /// already; when the queue ran out meanwhile, the first of them plays.
    private func extendRadio() {
        guard let seed = radioSeed, let token = radioToken, radioTask == nil else { return }
        let generation = radioGeneration
        radioTask = Task {
            let more = try? await YTMusic.radio(from: seed.id, token: token)
            guard radioGeneration == generation else { return }
            radioTask = nil
            if let (tracks, next) = more {
                let ids = Set(queue.map(\.id))
                queue += tracks.filter { !$0.unplayable && !ids.contains($0.id) }
                radioToken = next
                persist()
            }
            guard advancesOnRadio else { return }
            advancesOnRadio = false
            if index + 1 < queue.count {
                index += 1
                load(autoplay: isPlaying)
            } else {
                errorMessage = "电台没能接上下一首，请检查网络"
                stopAtEnd()
            }
        }
    }

    // MARK: Events

    private func tick(_ time: CMTime) {
        guard !isScrubbing, !isLoading, player.currentItem != nil else { return }
        let t = time.seconds
        if t.isFinite { position = t }
        #if DEBUG
        if let started = loadStarted, t > 0.05 {
            print("[timing] \(current?.id ?? "") audible +\(Self.elapsed(started))ms")
            loadStarted = nil
        }
        #endif
        // YouTube's audio is fragmented MP4, whose length AVPlayer guesses
        // wrong (often double): the length YouTube says is trusted first.
        if duration == 0, let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        // A song counts as played some seconds in, as YouTube's player says.
        if !reportedPlay, position >= 10, reportsPlays, Auth.shared.isSignedIn, let id = current?.id {
            reportedPlay = true
            Task.detached(priority: .utility) { try? await YTMusic.registerPlayback(id) }
        }
    }

    /// Goes by what the player is doing when the main actor gets here, not
    /// by the change that called: that may be stale by now, as a new item's
    /// own pause is once start() has set it playing.
    private func controlStatusChanged() {
        guard !isLoading else { return }
        // A failed item stops the player: itemFailed says what comes next,
        // and needs to know whether it was playing.
        if player.currentItem?.status == .failed { return }
        switch player.timeControlStatus {
        case .playing:
            isPlaying = true
            isBuffering = false
        case .waitingToPlayAtSpecifiedRate:
            // Waiting for data at the very end is the end. It is seen here,
            // not on a tick: while the player waits its clock stands still,
            // and no tick comes.
            let at = player.currentTime().seconds
            if duration > 0, at.isFinite, at >= duration - 1 {
                itemEnded(player.currentItem)
                return
            }
            // Set to play, and waiting for the sound to come.
            isPlaying = true
            isBuffering = true
        case .paused:
            isBuffering = false
            isPlaying = false
        @unknown default:
            break
        }
        updateNowPlaying()
    }

    private func itemEnded(_ item: AVPlayerItem?) {
        guard let item, item === player.currentItem, endedItem !== item else { return }
        endedItem = item
        advance(auto: true)
    }

    private func interrupted(_ type: AVAudioSession.InterruptionType?, _ options: AVAudioSession.InterruptionOptions) {
        switch type {
        case .began:
            isPlaying = false
            updateNowPlaying()
        case .ended:
            if options.contains(.shouldResume) { resume() }
        default:
            break
        }
    }

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
    }

    // MARK: Now Playing

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            MainActor.assumeIsolated { self?.seek(to: t) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistLine,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying && !isBuffering ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = track.album?.name { info[MPMediaItemPropertyAlbumTitle] = album }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if artworkTrackID == track.id, let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        } else {
            loadArtwork(for: track)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func loadArtwork(for track: Track) {
        guard artworkTrackID != track.id else { return }
        artworkTrackID = track.id
        artwork = nil
        guard let url = track.artwork(600) else { return }
        Task {
            guard let image = await ImageLoader.shared.image(for: url), current?.id == track.id else { return }
            artwork = Self.artwork(image)
            updateNowPlaying()
        }
    }

    /// MediaPlayer asks for the picture off the main thread: the closure
    /// must not be the main actor's.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    #if DEBUG
    @ObservationIgnored private var loadStarted: ContinuousClock.Instant?

    private static func elapsed(_ t: ContinuousClock.Instant?) -> Int {
        guard let t else { return -1 }
        let d = ContinuousClock.now - t
        return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    }

    @ObservationIgnored private var debugQuiet = false

    /// Near silent rather than muted: a muted HLS item's clock stands still.
    func debugMute() {
        debugQuiet = true
        applyVolume()
    }
    #endif

    // MARK: Persistence

    private struct Snapshot: Codable {
        var queue: [Track]
        var index: Int
        var position: TimeInterval
        var repeatMode: RepeatMode
    }

    private static var snapshotURL: URL {
        URL.applicationSupportDirectory.appending(path: "queue.json")
    }

    /// Keeps the queue and where it was, to go on from after a relaunch.
    func persist() {
        let snap = Snapshot(queue: queue, index: index, position: position, repeatMode: repeatMode)
        let url = Self.snapshotURL
        Task.detached(priority: .background) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snap) { try? data.write(to: url, options: .atomic) }
        }
    }

    private func restore() {
        guard let data = try? Data(contentsOf: Self.snapshotURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data),
              snap.queue.indices.contains(snap.index)
        else { return }
        queue = snap.queue
        index = snap.index
        position = snap.position
        repeatMode = snap.repeatMode
        duration = current?.duration ?? 0
        updateNowPlaying()
    }
}
