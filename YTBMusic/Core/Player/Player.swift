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
    /// What plays on once the queue nears its end, unasked.
    enum Station: Equatable {
        /// YouTube Music's radio of a song: songs like it.
        case radio(Track)
        /// A mood or a genre: a few songs of one of its playlists after another.
        case channel(Channel)
        /// An artist's shuffle or radio, by the artist's name.
        case artist(String, Mix)
        /// Songs like the last of a list that ran out.
        case autoplay(Track)

        /// What the player calls it.
        var label: String {
            switch self {
            case .radio, .channel: "电台"
            case .artist(_, let mix): mix.kind == .shuffle ? "随机播放" : "电台"
            case .autoplay: "自动播放"
            }
        }

        var name: String {
            switch self {
            case .radio(let t): t.title
            case .channel(let c): c.title
            case .artist(let name, _): name
            case .autoplay(let t): "与「\(t.title)」相似"
            }
        }

        /// What its songs are kept as played from: autoplay's from nothing
        /// chosen.
        var source: PlaySource? {
            switch self {
            case .radio(let t): PlaySource(kind: .radio, ref: t.id, title: t.title)
            case .channel(let c): PlaySource(kind: .channel, ref: c.id, title: c.title)
            case .artist(let name, _): PlaySource(kind: .artist, ref: name, title: name)
            case .autoplay: nil
            }
        }
    }

    /// Where the queue was chosen from: a playlist, an album, an artist's
    /// songs, a station. Its songs are kept with it in the cache, which
    /// sorts them by it.
    private(set) var source: PlaySource?
    /// The songs of the queue that came from it: not those added to it
    /// since, nor autoplay's.
    @ObservationIgnored private var sourceIDs: Set<String> = []

    /// What the song playing was played from, if from anything.
    var playingSource: PlaySource? {
        guard let current, sourceIDs.contains(current.id) else { return nil }
        return source
    }

    private func setSource(_ source: PlaySource?, _ tracks: [Track]) {
        self.source = source
        sourceIDs = source == nil ? [] : Set(tracks.map(\.id))
    }

    /// What the queue goes on with, while it goes on: it grows as it nears its end.
    private(set) var station: Station?
    /// The station the song playing comes from: autoplay's only past the
    /// list it follows.
    var playingStation: Station? {
        if case .autoplay = station, index < autoplayFrom { return nil }
        return station
    }
    /// Where autoplay's songs start in the queue.
    private var autoplayFrom = 0
    /// The channel or artist's mix whose first songs are on their way, to show it so.
    private(set) var startingStation: Station?
    /// The station has nothing more to give.
    private var stationEnded = false
    /// An album or a playlist played to its end goes on with songs like
    /// its last, as YouTube Music's autoplay does.
    var autoplay: Bool = UserDefaults.standard.object(forKey: "autoplay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "autoplay") }
    }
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
    var quality: AudioQuality = AudioQuality(rawValue: UserDefaults.standard.string(forKey: "audioQuality") ?? "") ?? .standard {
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
        if Auth.shared.isSignedIn {
            Task.detached(priority: .utility) { await PlayerSolver.shared.prepare() }
        }
    }

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upcoming: ArraySlice<Track> { queue.indices.contains(index) ? queue[(index + 1)...] : [] }
    var hasNext: Bool {
        QueueStep.next(after: index, count: queue.count, wraps: repeatMode == .all, playable: playableAt) != nil
            || (goesOn && !network.isOffline)
    }

    /// Whether a song can play now: offline, only what is all on disk.
    func canPlay(_ track: Track) -> Bool {
        !track.unplayable && (!network.isOffline || !cacheIndex.isLoaded || cacheIndex.isCached(track.id))
    }

    private func playableAt(_ i: Int) -> Bool { canPlay(queue[i]) }

    /// The same, a network gone only this moment taken as coming back: the
    /// next song waits for it a little, rather than the queue leap to the
    /// next cached one.
    private func playableSoon(_ i: Int) -> Bool {
        canPlay(queue[i]) || (network.justWentOffline && !queue[i].unplayable)
    }

    /// Whether songs come after the queue's last, unasked.
    private var goesOn: Bool {
        if station != nil { return !stationEnded }
        return autoplay && repeatMode != .all && !queue.isEmpty
    }

    @ObservationIgnored private var player = AVPlayer()
    @ObservationIgnored private let network = AppNetwork.shared
    @ObservationIgnored private let cacheIndex = AudioCacheIndex.shared
    /// Another app's sound cut the music off.
    @ObservationIgnored private var interruption = Interruption()
    /// Watches for that sound to stop.
    @ObservationIgnored private var interruptionTask: Task<Void, Never>?
    /// Leaves the song that stalls offline, half a minute on.
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    /// Finds the song playing another address, its own having stopped working.
    @ObservationIgnored private var renewTask: Task<Void, Never>?
    /// The addresses found for it in a row that nothing came from.
    @ObservationIgnored private var renewals = 0
    /// When the system's audio last broke down.
    @ObservationIgnored private var brokeDownAt: Date?
    /// Loads the song again once the system's audio may be back.
    @ObservationIgnored private var recoverTask: Task<Void, Never>?
    /// The player stopped without being asked to, and hasn't played since.
    @ObservationIgnored private var stoppedItself = false
    /// What the song playing is kept on disk by.
    @ObservationIgnored private var currentKey: String?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var controlObservation: NSKeyValueObservation?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// The station's songs being fetched, its first or more of them: one at a time.
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    /// A radio's next page, after its first.
    @ObservationIgnored private var radioToken: String?
    /// A channel's playlists not played from yet.
    @ObservationIgnored private var channelPlaylists: [PlaylistItem] = []
    /// Counts stations started and stopped: a fetch for an older one changes nothing.
    @ObservationIgnored private var radioGeneration = 0
    /// The queue ran out before the station's next songs came: the first of
    /// them plays when they do.
    @ObservationIgnored private var advancesOnRadio = false
    @ObservationIgnored private var streams: [String: AudioStream] = [:]
    @ObservationIgnored private var currentGain = 0.0
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var isScrubbing = false
    @ObservationIgnored private var failures = FailureRun()
    @ObservationIgnored private var retriedExpired = false
    /// The seek under way, till the player is there: its clock still says
    /// where it was, which is not where to go on from if it fails.
    @ObservationIgnored private var seeking: UUID?
    /// Where in the song its item was set to play from.
    @ObservationIgnored private var startedAt: TimeInterval = 0
    /// The item whose end was acted on, so its end isn't acted on twice.
    @ObservationIgnored private weak var endedItem: AVPlayerItem?
    /// Where the song playing was cut short, and loaded again from.
    @ObservationIgnored private var cutShortAt: TimeInterval?
    @ObservationIgnored private var artworkTrackID: String?
    /// The song whose play was told to YouTube, once per time it starts.
    @ObservationIgnored private var reportedPlay = false
    @ObservationIgnored private var artwork: MPMediaItemArtwork?

    private init() {
        setUpPlayer()
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.mediaServicesReset() }
        }
        nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.itemEnded(item) }
        }
        // Said of a song that stops coming in midway: its item's status
        // doesn't change, and the player only pauses.
        nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            MainActor.assumeIsolated { self?.itemFailed(item, error) }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo
            let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let reason = (info?[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init)
            let options = (info?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated { self?.interrupted(type, reason, options) }
        }
        nc.addObserver(forName: .networkStatusChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkChanged() }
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
        // Even with nothing restored: the widget may still show a song.
        WidgetPublisher.shared.playerChanged()
    }

    private func setUpPlayer() {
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
    }

    /// The system's audio broke down and came back: no player made before
    /// plays anything again, whatever the song. Another takes its place.
    private func mediaServicesReset() {
        Self.log("media services reset, playing \(isPlaying)")
        recoverTask?.cancel()
        // One breakdown, however many times it is told or tried again.
        if !isBrokenDown { brokeDownAt = .now }
        let hadItem = player.currentItem != nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        controlObservation = nil
        statusObservation = nil
        player = AVPlayer()
        setUpPlayer()
        if hadItem { load(autoplay: isPlaying, startAt: position, resuming: isUnderWay) }
    }

    /// The system's audio broke down a moment ago, and may not be back yet.
    private var isBrokenDown: Bool {
        brokeDownAt.map { Date.now.timeIntervalSince($0) < Patience.total } ?? false
    }

    // MARK: Queue

    /// Plays tracks from the one at start, in place of what the queue had;
    /// from source, if they are a playlist's, an album's, an artist's.
    func play(_ tracks: [Track], at start: Int = 0, from source: PlaySource? = nil) {
        let playable = tracks.filter { !$0.unplayable }
        guard !playable.isEmpty else { return }
        let startID = tracks.indices.contains(start) ? tracks[start].id : playable[0].id
        // Offline, from the first that is cached: the list stays whole, the
        // rest playing once the network is back.
        guard let first = QueueStep.start(at: playable.firstIndex { $0.id == startID } ?? 0, count: playable.count,
                                          playable: { canPlay(playable[$0]) })
        else {
            errorMessage = "这些歌还没有缓存，联网后才能播放"
            return
        }
        stopStation()
        failures.over()
        queue = playable
        index = first
        setSource(source, playable)
        load(autoplay: true)
    }

    func shuffle(_ tracks: [Track], from source: PlaySource? = nil) {
        play(tracks.filter { !$0.unplayable }.shuffled(), from: source)
    }

    /// Plays a radio of songs like track, starting with it.
    func startRadio(from track: Track) {
        stopStation()
        failures.over()
        queue = [track]
        index = 0
        station = .radio(track)
        setSource(Station.radio(track).source, queue)
        // Its songs are asked for as it loads, the queue being one long.
        load(autoplay: true)
    }

    /// Plays a mood or a genre: a few songs of one of its playlists, then
    /// of another, without end. What plays goes on till its songs come.
    func startChannel(_ channel: Channel) {
        begin(.channel(channel))
    }

    /// Plays an artist's shuffle or radio, without end. What plays goes on
    /// till its songs come.
    func startMix(_ mix: Mix, of artist: String) {
        begin(.artist(artist, mix))
    }

    /// Plays a station whose first songs are fetched before any plays; the
    /// one playing already goes on, or on from where it paused.
    private func begin(_ station: Station) {
        if self.station == station, current != nil {
            if !isPlaying { resume() }
            return
        }
        startingStation = station
        Task {
            var batch: Batch?
            // Nothing playable: a channel's next playlist, or the same list
            // asked again, a few times.
            for _ in 0..<3 where (batch?.tracks.isEmpty ?? true) {
                guard let b = try? await Self.batch(station, token: nil, playlists: batch?.playlists ?? []) else { break }
                batch = b
            }
            guard startingStation == station else { return }
            startingStation = nil
            guard let batch, !batch.tracks.isEmpty else {
                errorMessage = "「\(station.name)」暂时放不了，请稍后再试"
                return
            }
            stopStation()
            failures.over()
            queue = batch.tracks
            index = 0
            self.station = station
            setSource(station.source, queue)
            channelPlaylists = batch.playlists
            radioToken = batch.token
            stationEnded = batch.ended
            load(autoplay: true)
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
        guard queue.indices.contains(i), canPlay(queue[i]) else { return }
        failures.over()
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
        settleInterruption()
        failures.over()
        guard current != nil else { return }
        activateSession()
        // The next song plays as soon as the radio brings it.
        if advancesOnRadio {
            isPlaying = true
            updateNowPlaying()
            return
        }
        // None, or one that failed while it was paused, which never plays.
        if player.currentItem == nil || player.currentItem?.status == .failed {
            load(autoplay: true, startAt: position)
            return
        }
        isPlaying = true
        player.play()
        updateNowPlaying()
        reloadIfUnserved()
    }

    /// The local server may be gone from where the song plays from, after a
    /// while in the background: the song is loaded again, where it is,
    /// before what the player holds of it runs out.
    private func reloadIfUnserved() {
        guard let item = player.currentItem, let url = (item.asset as? AVURLAsset)?.url, url.host == "127.0.0.1" else { return }
        Task {
            guard await !LocalAudioServer.shared.serves(url), item === player.currentItem else { return }
            load(autoplay: isPlaying, startAt: position, resuming: isUnderWay)
        }
    }

    func pause() {
        settleInterruption()
        stoppedItself = false
        isPlaying = false
        player.pause()
        updateNowPlaying()
        persist()
    }

    func next() {
        Self.log("next asked for")
        failures.over()
        advance(auto: false)
    }

    func previous() {
        guard position <= 3, let i = QueueStep.previous(before: index, playable: playableAt) else {
            seek(to: 0)
            return
        }
        Self.log("previous asked for")
        failures.over()
        index = i
        load(autoplay: true)
    }

    func seek(to seconds: TimeInterval) {
        let t = max(0, min(seconds, duration > 0 ? duration - 0.5 : seconds))
        position = t
        if player.currentItem == nil {
            persist()
            return
        }
        movePlayer(to: t)
    }

    private func movePlayer(to seconds: TimeInterval) {
        let id = UUID()
        seeking = id
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seeking == id else { return }
                self.seeking = nil
                // Played again, it ends again.
                self.endedItem = nil
                self.updateNowPlaying()
            }
        }
    }

    /// While the progress bar is dragged, ticks don't move it back.
    func scrubbing(_ on: Bool) {
        isScrubbing = on
    }

    /// To the next song that can play. `skipping` the one that couldn't,
    /// rather than one ended, even repeating one goes on.
    private func advance(auto: Bool, skipping: Bool = false) {
        if auto, repeatMode == .one, !skipping {
            endedItem = nil
            seek(to: 0)
            player.play()
            return
        }
        let autoplay = auto || isPlaying || player.currentItem == nil
        if let i = QueueStep.next(after: index, count: queue.count, wraps: repeatMode == .all, playable: skipping ? playableAt : playableSoon) {
            index = i
        } else if goesOn, !network.isOffline {
            // The station's next songs are on their way: this one shows as
            // loading till they come, rather than as stopped, and the ended
            // item's own pause is not taken for one.
            if station == nil { startAutoplay() }
            advancesOnRadio = true
            isLoading = true
            isPlaying = autoplay
            isBuffering = true
            updateNowPlaying()
            extendStation()
            return
        } else {
            if network.isOffline, index + 1 < queue.count || goesOn {
                errorMessage = "后面的歌还没有缓存，联网后才能继续"
            }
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

    /// Loads the queue's current song, from startAt; `resuming`, to go on
    /// with it where it broke off, which offline is worth a longer wait.
    private func load(autoplay: Bool, startAt: TimeInterval = 0, anonymous: Bool = false, resuming: Bool = false) {
        #if DEBUG
        loadStarted = .now
        #endif
        loadTask?.cancel()
        stallTask?.cancel()
        renewTask?.cancel()
        renewals = 0
        cutShortAt = nil
        stoppedItself = false
        advancesOnRadio = false
        currentKey = nil
        guard let track = current else {
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            return
        }
        if autoplay {
            settleInterruption()
            activateSession()
        }
        statusObservation = nil
        player.replaceCurrentItem(with: nil)
        isLoading = true
        isBuffering = true
        isPlaying = autoplay
        position = startAt
        startedAt = startAt
        seeking = nil
        duration = track.duration ?? 0
        retriedExpired = false
        reportedPlay = false
        errorMessage = nil
        updateNowPlaying()
        persist()
        extendStationIfNeeded()

        loadTask = Task {
            do {
                var stream = try await address(of: track, anonymous: anonymous, resuming: resuming)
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
                // Kept with its audio, to be listed offline; never trimmed
                // while it plays.
                currentKey = stream.key
                AudioCache.setPlaying(stream.key)
                AudioCache.describe(current ?? track, key: stream.key, from: playingSource)
                // Paused by hand while it was waited for, it stays so.
                start(stream, autoplay: isPlaying, at: startAt)
                prefetchNext()
            } catch {
                guard !Task.isCancelled, current?.id == track.id else { return }
                cannotLoad(track, error, resuming: resuming)
            }
        }
    }

    /// Where a song streams, asked for again while what fails is the network
    /// or YouTube rather than the song, for half a minute. With no network
    /// it is waited for a few seconds, the cached songs playing on after
    /// that; as long as anything else if the song is `resuming`.
    private func address(of track: Track, anonymous: Bool, resuming: Bool) async throws -> AudioStream {
        let start = Date.now
        let time = BackgroundTime()
        defer { time.end() }
        var attempt = 0
        while true {
            do {
                return try await stream(for: track.id, anonymous: anonymous)
            } catch {
                try Task.checkCancellation()
                let left = Patience.total - Date.now.timeIntervalSince(start)
                // Is it the network that is gone (a plane's Wi-Fi, say)?
                if error.isNetworkFailure, !network.isOffline { _ = await network.verify() }
                let uncached = if case .notCached? = error as? MusicError { true } else { false }
                if network.isOffline {
                    guard left > 0, await network.comesBack(within: resuming ? left : 3, anyway: resuming) else { throw error }
                } else {
                    guard left > 0, uncached || error.isPassing else { throw error }
                    Self.log("no address for \(track.id), asking again: \(error.logged)")
                    try await Task.sleep(for: .seconds(Patience.wait(after: attempt)))
                    attempt += 1
                }
                try Task.checkCancellation()
            }
        }
    }

    /// No address was to be had for a song. Only one that can't be played is
    /// passed over for the next; for want of the network, the next is a
    /// cached one.
    private func cannotLoad(_ track: Track, _ error: Error, resuming: Bool) {
        if network.isOffline, resuming {
            leaveOffline()
        } else if !network.isOffline, error.isPassing {
            halt(error)
        } else {
            failed(track, error)
        }
    }

    /// The song playing stopped coming in: its address expired or is of the
    /// network left behind, or the server is in trouble. What came of it
    /// plays on meanwhile, and it goes on coming from another address.
    func downloadBroke(_ key: String, _ error: Error, cameSome: Bool) {
        guard key == currentKey, let track = current, let item = player.currentItem else { return }
        if cameSome { renewals = 0 }
        renewals += 1
        Self.log("\(track.id) stopped coming in, playing at \(Int(position))s, address \(renewals): \(error.logged)")
        guard renewals <= Patience.addresses else { return halt(error) }
        let nth = renewals, old = streams[key]
        // One that never gave anything: another source is tried.
        let anonymous = old?.fromAccount == true && !cameSome
        forgetAddress(of: track.id)
        renewTask?.cancel()
        renewTask = Task {
            do {
                try await Task.sleep(for: .seconds(Patience.wait(beforeAddress: nth)))
                let stream = try await address(of: track, anonymous: anonymous, resuming: true)
                guard !Task.isCancelled, item === player.currentItem else { return }
                if stream.key == key, let size = stream.size, size == old?.size {
                    AudioDownload.shared(key).configure(stream)
                } else {
                    // Another encoding: played on in a new item.
                    load(autoplay: isPlaying, startAt: position, anonymous: anonymous, resuming: true)
                    renewals = nth
                }
            } catch {
                guard !Task.isCancelled, item === player.currentItem else { return }
                cannotLoad(track, error, resuming: true)
            }
        }
    }

    private func forgetAddress(of id: String) {
        streams[AudioStream.cacheKey(id, hq: false)] = nil
        streams[AudioStream.cacheKey(id, hq: true)] = nil
    }

    /// Some of the song was heard: it is stayed with if it breaks off.
    private var isUnderWay: Bool { position > 1 }

    /// Offline for longer than was waited, the song can't go on: the next
    /// cached one plays, or with none, it stops where it is.
    private func leaveOffline() {
        guard isPlaying, QueueStep.next(after: index, count: queue.count, wraps: repeatMode == .all, playable: playableAt) != nil
        else { return halt(MusicError.offline) }
        Self.log("offline, leaves \(current?.id ?? "-") at \(Int(position))s for the next cached")
        advance(auto: true, skipping: true)
    }

    /// Stops at the song, which the network or YouTube keeps from coming,
    /// rather than go on as if it had ended: played again, it is loaded
    /// again, from where it was.
    private func halt(_ error: Error) {
        guard let track = current else { return }
        Self.log("stopped at \(track.id), \(Int(position))s, offline \(network.isOffline): \(error.logged)")
        loadTask?.cancel()
        renewTask?.cancel()
        stallTask?.cancel()
        statusObservation = nil
        // Or it waits for an item to play, as if one were loading.
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let currentKey { AudioDownload.shared(currentKey).giveUp() }
        currentKey = nil
        seeking = nil
        isLoading = false
        isBuffering = false
        isPlaying = false
        errorMessage = network.isOffline
            ? "网络不可用，先停在《\(track.title)》，联网后点播放继续"
            : "暂时连不上 YouTube，先停在《\(track.title)》，点播放重试"
        updateNowPlaying()
        persist()
    }

    private func start(_ stream: AudioStream, autoplay: Bool, at startAt: TimeInterval) {
        let item = AVPlayerItem(url: stream.url)
        let fromHere = stream.url.isFileURL || stream.url.host == "127.0.0.1"
        item.preferredForwardBufferDuration = 20
        if let end = SongEnd.time(stream: stream.duration, listed: current?.duration) {
            item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 1000)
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
        if startAt > 0 { movePlayer(to: startAt) }
        // Cut off while it loaded: it is there for when the music goes on.
        if autoplay, !interruption.isWaiting {
            player.play()
        } else {
            isBuffering = false
        }
        updateNowPlaying()
    }

    private func failed(_ track: Track, _ error: Error) {
        isLoading = false
        isBuffering = false
        failures.failed(track.id, at: index)
        Self.log("failed \(track.id) at \(index), \(failures.count) in a row, playing \(isPlaying) offline \(network.isOffline): \(error.logged)")
        // Offline, a song not cached is passed over without a word, and
        // the next cached one plays: only a run of them stops the queue.
        let missing = if case .notCached? = error as? MusicError { true } else { false }
        let passedOver = network.isOffline && (missing || error.isNetworkFailure)
        errorMessage = passedOver ? MusicError.notCached.localizedDescription : "《\(track.title)》\(error.localizedDescription)"
        // A song that won't stream is skipped, but not endlessly.
        if isPlaying, failures.goesOn(upTo: passedOver ? 10 : 3), hasNext {
            let why = errorMessage
            advance(auto: true, skipping: true)
            // Said as the next one loads, which clears what was said before.
            if !passedOver { errorMessage = why }
            return
        }
        isPlaying = false
        player.pause()
        if !passedOver, let i = failures.goesBack(from: index, in: queue.map(\.id)) {
            statusObservation = nil
            player.replaceCurrentItem(with: nil)
            currentKey = nil
            index = i
            position = 0
            duration = current?.duration ?? 0
            errorMessage = "连续 \(failures.count) 首都放不出来，先停在《\(queue[i].title)》。\(error.localizedDescription)"
            persist()
        }
        updateNowPlaying()
    }

    /// An item that fails is loaded again, once, and goes on where it was:
    /// its URL may have expired, or the local server been lost.
    private func itemFailed(_ item: AVPlayerItem?, _ error: Error?) {
        guard let item, item === player.currentItem, let track = current else { return }
        // It may have stopped the player before saying so.
        let wasPlaying = isPlaying || (stoppedItself && !interruption.isWaiting)
        Self.log("item failed \(track.id) at \(Int(position))s, retried \(retriedExpired) playing \(wasPlaying): \(error?.logged ?? "-")")
        // It's the player that is broken, not the song.
        if (error as? AVError)?.code == .mediaServicesWereReset, !retriedExpired {
            mediaServicesReset()
            retriedExpired = true
            return
        }
        // Nor is it the song when the new player fails at once, the system's
        // audio not being back yet: the song waits for it.
        if isBrokenDown {
            isPlaying = wasPlaying
            isBuffering = wasPlaying
            recoverTask?.cancel()
            recoverTask = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, item === player.currentItem else { return }
                mediaServicesReset()
            }
            return
        }
        // A signed URL may resolve but fail when the CDN serves it.
        // Spend the single retry on a different source in that case.
        let usedAccount = currentKey.flatMap { streams[$0] }?.fromAccount == true
        forgetAddress(of: track.id)
        if !retriedExpired {
            load(autoplay: wasPlaying, startAt: position, anonymous: usedAccount, resuming: isUnderWay)
            retriedExpired = true
            return
        }
        isPlaying = wasPlaying
        cannotLoad(track, error ?? MusicError.unavailable(nil), resuming: isUnderWay)
    }

    /// Quality determines which track to ask for, not whether to use
    /// the account. A complete local copy never needs a player request.
    private func stream(for id: String, anonymous: Bool = false) async throws -> AudioStream {
        if network.isOffline {
            if let local = AudioCache.bestComplete(id) { return local }
            throw MusicError.notCached
        }
        let useAccount = !anonymous && Auth.shared.isSignedIn
        let wantHQ = useAccount && quality == .high && hasPremium != false
        if useAccount, quality == .high, hasPremium == false {
            premiumIssues[id] = noMembership
                ? Self.noMembershipNote
                : "前几首都没有 256k 音轨，这次打开 app 期间不再尝试"
        }
        let standardKey = AudioStream.cacheKey(id, hq: false)
        if let local = AudioCache.complete(AudioStream.cacheKey(id, hq: true)) { return local }
        if wantHQ {
            if let s = fresh(AudioStream.cacheKey(id, hq: true)) { return s }
        } else {
            if let local = AudioCache.complete(standardKey) { return local }
            if let s = fresh(standardKey), !anonymous || !s.fromAccount { return s }
        }

        if useAccount {
            do {
                var (stream, issue) = try await YTMusic.accountStream(id, high: wantHQ)
                try Task.checkCancellation()
                if stream.hq {
                    premiumSeen = true
                    premiumMisses = 0
                    premiumIssues[id] = nil
                } else if let issue {
                    recordPremiumFailure(issue, for: id)
                    if let local = AudioCache.complete(standardKey) { return local }
                }
                stream.fromAccount = true
                return keep(stream)
            } catch {
                guard !error.isCancellation, !Task.isCancelled else { throw error }
                if wantHQ, !error.isNetworkFailure { recordPremiumFailure(error, for: id) }
                if let local = AudioCache.complete(standardKey) { return local }
                if network.isOffline { throw error }
                if case .captive? = error as? MusicError { throw error }
                if let s = fresh(standardKey) { return s }
                #if DEBUG
                print("[stream] account failed, trying anonymous: \(type(of: error))")
                #endif
            }
        }
        try Task.checkCancellation()
        let stream = try await YTMusic.anonymousStream(id)
        #if DEBUG
        print("[stream] anonymous itag=140")
        #endif
        return keep(stream)
    }

    private func recordPremiumFailure(_ error: Error, for id: String) {
        switch error {
        case YTMusic.PremiumError.noMembership:
            noMembership = true
            premiumFellBack(id, Self.noMembershipNote)
        case YTMusic.PremiumError.noStream:
            premiumMisses += 1
            premiumFellBack(id, "YouTube 没给这首 256k 音轨")
        case YTMusic.PremiumError.signedOut:
            premiumFellBack(id, "YouTube 没把播放请求当成已登录，请重新登录试试")
        default:
            premiumFellBack(id, "取 256k 时出错：\(error.localizedDescription)")
        }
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
        guard !network.isOffline, index + 1 < queue.count else { return }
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

    private func stopStation() {
        radioGeneration += 1
        radioTask?.cancel()
        radioTask = nil
        station = nil
        startingStation = nil
        stationEnded = false
        radioToken = nil
        channelPlaylists = []
        advancesOnRadio = false
    }

    /// A few songs from the end, the station is asked for more; two from
    /// the end of a list, autoplay takes it on.
    private func extendStationIfNeeded() {
        guard !network.isOffline else { return }
        let left = queue.count - index - 1
        if station == nil, autoplay, repeatMode != .all, left < 2 { startAutoplay() }
        if station != nil, left < 5 { extendStation() }
    }

    private func startAutoplay() {
        guard let last = queue.last else { return }
        station = .autoplay(last)
        autoplayFrom = queue.count
    }

    /// Asks the station for more, unless it is being asked already; when
    /// the queue ran out meanwhile, the first of them plays.
    private func extendStation() {
        guard let station, !stationEnded, radioTask == nil else { return }
        let generation = radioGeneration
        radioTask = Task {
            let wasLast = index + 1 >= queue.count
            var added = 0
            // Only songs queued already: once more, a few times.
            for _ in 0..<3 where added == 0 && !stationEnded {
                let batch = try? await Self.batch(station, token: radioToken, playlists: channelPlaylists)
                guard radioGeneration == generation else { return }
                guard let batch else { break }
                radioToken = batch.token
                channelPlaylists = batch.playlists
                stationEnded = batch.ended
                // A station's more songs, as played from it; autoplay's not.
                if let s = station.source, s == source { sourceIDs.formUnion(batch.tracks.map(\.id)) }
                added += merge(batch.tracks)
            }
            radioTask = nil
            if added > 0 { persist() }
            if advancesOnRadio {
                advancesOnRadio = false
                if index + 1 < queue.count {
                    index += 1
                    load(autoplay: isPlaying)
                } else {
                    errorMessage = stationEnded ? "电台暂时没有更多歌曲" : "电台没能接上下一首，请检查网络"
                    stopAtEnd()
                }
            } else if wasLast, added > 0 {
                prefetchNext()
            }
        }
    }

    /// Songs a station gives, and where it goes on from after them.
    private struct Batch {
        var tracks: [Track]
        var token: String?
        var playlists: [PlaylistItem]
        var ended: Bool
    }

    /// A station's next songs: a radio's next page (its first without a
    /// token), or some of a channel's next playlist, shuffled.
    private static func batch(_ station: Station, token: String?, playlists: [PlaylistItem]) async throws -> Batch {
        switch station {
        case .radio(let seed), .autoplay(let seed):
            let (tracks, next) = try await YTMusic.radio(from: seed.id, token: token)
            return Batch(tracks: tracks, token: next, playlists: [], ended: next == nil)
        case .artist(_, let mix):
            let (tracks, next) = try await YTMusic.mix(mix, token: token)
            return Batch(tracks: tracks.filter { !$0.unplayable }, token: next, playlists: [], ended: next == nil)
        case .channel(let channel):
            var left = playlists
            // All played from: round again, in another order.
            if left.isEmpty { left = try await YTMusic.channelPlaylists(channel).shuffled() }
            guard !left.isEmpty else { return Batch(tracks: [], token: nil, playlists: [], ended: true) }
            let pick = left.removeFirst()
            let tracks = HomeFilter.tracks(try await YTMusic.playlist(pick.id).tracks, of: channel).filter { !$0.unplayable }.shuffled()
            return Batch(tracks: Array(tracks.prefix(30)), token: nil, playlists: left, ended: false)
        }
    }

    /// Adds the songs not queued yet, and how many. One queued already but
    /// known less well, as a suggestion is (no length, no album), takes
    /// what these know of it.
    private func merge(_ tracks: [Track]) -> Int {
        var ids = Set(queue.map(\.id))
        var added = 0
        for t in tracks where !t.unplayable {
            if ids.insert(t.id).inserted {
                queue.append(t)
                added += 1
                continue
            }
            guard let i = queue.firstIndex(where: { $0.id == t.id }), queue[i].duration == nil else { continue }
            var fuller = t
            if fuller.thumbnail == nil { fuller.thumbnail = queue[i].thumbnail }
            queue[i] = fuller
            if case .radio(let seed) = station, seed.id == t.id { station = .radio(fuller) }
            if i == index {
                if let currentKey { AudioCache.describe(fuller, key: currentKey) }
                if duration == 0 { duration = fuller.duration ?? 0 }
                artworkTrackID = nil
                updateNowPlaying()
            }
        }
        return added
    }

    // MARK: Events

    private func tick(_ time: CMTime) {
        guard !isScrubbing, !isLoading, seeking == nil, player.currentItem != nil else { return }
        let t = time.seconds
        if t.isFinite { position = t }
        // Run on into the silence after the song, whatever let it.
        if t.isFinite, SongEnd.isPast(t, duration: duration), player.timeControlStatus == .playing {
            Self.log("ran past the end \(current?.id ?? "") at \(Int(t))s of \(Int(duration))s, end set at \(player.currentItem?.forwardPlaybackEndTime.seconds ?? .nan)")
            itemEnded(player.currentItem)
            return
        }
        // Heard: whatever failed before is behind, and a failure later on
        // is another, with a retry of its own.
        if t > startedAt + 1, player.timeControlStatus == .playing {
            failures.over()
            retriedExpired = false
        }
        #if DEBUG
        if let started = loadStarted, t > 0.05 {
            print("[timing] \(current?.id ?? "") audible +\(Self.elapsed(started))ms")
            loadStarted = nil
        }
        #endif
        // YouTube's audio is fragmented MP4, whose length AVPlayer guesses
        // wrong (often double): the length YouTube says is trusted first.
        if duration == 0, let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        #if DEBUG
        // Played for a test, not for anyone.
        if debugQuiet { reportedPlay = true }
        #endif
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
            stallTask?.cancel()
            stoppedItself = false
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
            leaveIfStalledOffline()
        case .paused:
            if isPlaying {
                interruption.playerStopped()
                stoppedItself = true
            }
            stallTask?.cancel()
            isBuffering = false
            isPlaying = false
        @unknown default:
            break
        }
        updateNowPlaying()
    }

    /// Offline, a song not all on disk stops where its download did. The
    /// network, gone in a lift or a tunnel, is waited for; still waiting
    /// half a minute on, or a few seconds if offline by choice, it is left.
    private func leaveIfStalledOffline() {
        stallTask?.cancel()
        guard network.isOffline, let track = current, AudioCache.bestComplete(track.id) == nil else { return }
        stallTask = Task {
            let time = BackgroundTime()
            defer { time.end() }
            try? await Task.sleep(for: .seconds(network.manualOffline ? 3 : Patience.total))
            guard !Task.isCancelled, current?.id == track.id, network.isOffline,
                  player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            else { return }
            leaveOffline()
        }
    }

    /// Offline, a song stalled for want of the network is left in the end;
    /// back online, the downloads go on, and the next song is fetched ahead.
    private func networkChanged() {
        WidgetPublisher.shared.playerChanged()
        Self.log(network.isOffline ? "network gone" : "network back")
        if network.isOffline {
            cacheIndex.pauseGenreLookup()
            if player.timeControlStatus == .waitingToPlayAtSpecifiedRate { leaveIfStalledOffline() }
        } else {
            stallTask?.cancel()
            AudioDownload.resumeAll()
            if player.currentItem != nil { prefetchNext() }
            Task {
                await cacheIndex.describeUntitled()
                cacheIndex.identifyGenres()
            }
        }
    }

    private func itemEnded(_ item: AVPlayerItem?) {
        guard let item, item === player.currentItem, endedItem !== item else { return }
        endedItem = item
        // While the progress bar is dragged, `position` stands still.
        let at = max(position, item.currentTime().seconds)
        if SongEnd.isEarly(at, duration: duration, before: cutShortAt) {
            Self.log("cut short \(current?.id ?? "-") at \(Int(at))s of \(Int(duration))s, goes on from there")
            load(autoplay: true, startAt: at, resuming: true)
            cutShortAt = at
            return
        }
        Self.log("ended \(current?.id ?? "-") at \(Int(position))s of \(Int(duration))s")
        advance(auto: true)
    }

    /// Cut off by another app's sound, the music goes on when that ends:
    /// told so, whether or not told to resume, which many apps leave out;
    /// or found to have stopped, since nobody need tell.
    private func interrupted(
        _ type: AVAudioSession.InterruptionType?,
        _ reason: AVAudioSession.InterruptionReason?,
        _ options: AVAudioSession.InterruptionOptions
    ) {
        Self.log("\(type == .began ? "began" : "ended") reason \(reason?.rawValue ?? 0) says to resume \(options.contains(.shouldResume)) playing \(isPlaying)")
        switch type {
        case .began:
            // What it played on went away: not for something else to play.
            if reason != .routeDisconnected { interruption.began(whilePlaying: isPlaying) }
            isPlaying = false
            updateNowPlaying()
            if interruption.isWaiting { watchInterruption() }
        case .ended:
            if !goOn() { watchInterruption() }
        default:
            break
        }
    }

    /// Goes on where it was cut off, unless the sound isn't to be had yet.
    @discardableResult
    private func goOn() -> Bool {
        guard interruption.isWaiting else { return true }
        guard activateSession() else { return false }
        Self.log("goes on")
        resume()
        return true
    }

    /// Looks each second whether the other app has gone quiet, for as long as
    /// the system lets the app run: half a minute or so in the background.
    /// Past that, it goes on when told of the end or when the app is back.
    private func watchInterruption() {
        guard interruption.isWaiting else { return }
        interruptionTask?.cancel()
        interruptionTask = Task {
            let app = UIApplication.shared
            let id = app.beginBackgroundTask {
                MainActor.assumeIsolated { self.interruptionTask?.cancel() }
            }
            defer { app.endBackgroundTask(id) }
            var quiet = 0
            for _ in 0..<180 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, interruption.isWaiting, app.backgroundTimeRemaining > 2 else { break }
                // Quiet between two videos is not the end of them.
                quiet = AVAudioSession.sharedInstance().isOtherAudioPlaying ? 0 : quiet + 1
                if quiet >= 2, goOn() { return }
            }
            Self.log("stopped looking, quiet \(quiet), waiting \(interruption.isWaiting)")
        }
    }

    /// The app is on screen again: the music cut off a while ago goes on,
    /// unless something else plays.
    func cameBack() {
        guard interruption.goesOnWhenBack(), !AVAudioSession.sharedInstance().isOtherAudioPlaying else { return }
        goOn()
    }

    private func settleInterruption() {
        interruption.settled()
        interruptionTask?.cancel()
        interruptionTask = nil
    }

    /// How music was cut off and went on, what failed to play and why the
    /// song changed, into Documents/playback.log: it happens on a phone, away
    /// from the debugger. Settings shares it.
    nonisolated static func log(_ line: String) {
        #if DEBUG
        print("[log] \(line)")
        #endif
        logQueue.async {
            let url = logURL
            var log = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            log += "\(Date.now.formatted(.iso8601)) \(line)\n"
            try? log.suffix(40_000).write(to: url, atomically: true, encoding: .utf8)
        }
    }
    nonisolated static let logURL = URL.documentsDirectory.appending(path: "playback.log")
    private nonisolated static let logQueue = DispatchQueue(label: "playback-log", qos: .utility)

    /// Whether the sound is the app's now.
    @discardableResult
    private func activateSession() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try session.setActive(true)
            return true
        } catch {
            if interruption.isWaiting { Self.log("no sound yet: \((error as NSError).code)") }
            return false
        }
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
        WidgetPublisher.shared.playerChanged()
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

    /// From the defaults too: launched by the widget, the app has no arguments.
    @ObservationIgnored private var debugQuiet = UserDefaults.standard.bool(forKey: "debugQuiet")

    /// Near silent rather than muted: a muted HLS item's clock stands still.
    func debugMute() {
        debugQuiet = true
        applyVolume()
    }

    /// Stops the sound as the system does when another app takes it.
    func debugCutOff() { player.pause() }

    /// Fails the item playing, as the player does.
    func debugFail(_ error: NSError) { itemFailed(player.currentItem, error) }
    var debugHasItem: Bool { player.currentItem != nil }
    #endif

    // MARK: Persistence

    private struct Snapshot: Codable {
        var queue: [Track]
        var index: Int
        var position: TimeInterval
        var repeatMode: RepeatMode
        /// Where the queue came from, and which of its songs: none before.
        var source: PlaySource?
        var sourceIDs: [String]?
    }

    private static var snapshotURL: URL {
        URL.applicationSupportDirectory.appending(path: "queue.json")
    }

    /// Keeps the queue and where it was, to go on from after a relaunch.
    func persist() {
        WidgetPublisher.shared.playerChanged()
        #if DEBUG
        // A playback probe may replace the queue many times in a single run.
        // Nor is the queue touched by measuring how it plays.
        let scene = UserDefaults.standard.string(forKey: "scene") ?? ""
        if scene.hasPrefix("playtest:") || scene.hasPrefix("energytest:") { return }
        #endif
        let snap = Snapshot(queue: queue, index: index, position: position, repeatMode: repeatMode,
                            source: source, sourceIDs: source == nil ? nil : Array(sourceIDs))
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
        source = snap.source
        sourceIDs = Set(snap.sourceIDs ?? [])
        duration = current?.duration ?? 0
        updateNowPlaying()
    }
}

/// Keeps the app running in the background while a song is waited for, as
/// long as the system lets it: with no sound playing, it would be suspended.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
