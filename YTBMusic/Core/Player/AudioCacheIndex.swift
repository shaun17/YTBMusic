import Foundation
import Observation

/// The songs all on disk, by video ID, as the app lists and plays them
/// offline: read from their files at launch, then kept up as songs come,
/// get described and go. The files say what is cached; this only shows it.
@MainActor
@Observable
final class AudioCacheIndex {
    static let shared = AudioCacheIndex()

    struct Entry: Sendable, Equatable {
        /// None for what was cached before songs were kept with their audio.
        var track: Track?
        /// Bytes at 128 kbps, if all of it is there.
        var standard: Int64?
        /// Bytes at 256 kbps, if all of it is there.
        var hq: Int64?
        var lastUsed: Date = .distantPast
        var pinned = false
        /// Where it was played from, the latest first.
        var sources: [PlaySource] = []

        var bytes: Int64 { (standard ?? 0) + (hq ?? 0) }
    }

    private(set) var entries: [String: Entry] = [:]
    /// Read from disk: till then nothing is taken for uncached.
    private(set) var isLoaded = false
    @ObservationIgnored private var describing = false
    let genres = GenreStore()
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var nextLookup = Date.distantPast
    private(set) var identifyingGenres = false

    private init() {}

    func isCached(_ videoID: String) -> Bool { entries[videoID] != nil }

    /// The songs that can be listed, the latest played first.
    var tracks: [Track] {
        entries.values.filter { $0.track != nil }.sorted { $0.lastUsed > $1.lastUsed }.compactMap(\.track)
    }

    /// Songs cached without what they are, listed once played again.
    var untitledCount: Int { entries.values.count(where: { $0.track == nil }) }

    var categories: PlaySource.Categories {
        PlaySource.Categories(entries.values.sorted { $0.lastUsed > $1.lastUsed }.compactMap { entry in
            guard let track = entry.track else { return nil }
            return (track, entry.sources)
        })
    }

    var totalBytes: Int64 { entries.values.reduce(0) { $0 + $1.bytes } }

    func genre(for id: String) -> MusicGenre {
        genres.genre(for: id, sources: entries[id]?.sources ?? [])
    }

    var genreGroups: [(genre: MusicGenre, tracks: [Track])] {
        let grouped = Dictionary(grouping: tracks) { genre(for: $0.id) }
        return MusicGenre.allCases.compactMap { genre in
            guard let songs = grouped[genre] else { return nil }
            return (genre, songs)
        }
    }

    /// A single worker for both old and newly cached songs. Space requests
    /// to stay within the iTunes Search API's 20 per minute.
    func identifyGenres() {
        guard isLoaded, !AppNetwork.isOfflineNow, lookup == nil else { return }
        lookup = Task(priority: .utility) {
            defer {
                identifyingGenres = false
                lookup = nil
                if Task.isCancelled && !AppNetwork.isOfflineNow { identifyGenres() }
            }
            var failures = 0
            while !AppNetwork.isOfflineNow, !Task.isCancelled {
                guard let track = tracks.first(where: {
                    genres.needsLookup($0.id, sources: entries[$0.id]?.sources ?? [])
                }) else { return }
                identifyingGenres = true
                if nextLookup > .now {
                    try? await Task.sleep(for: .seconds(nextLookup.timeIntervalSinceNow))
                    continue
                }
                nextLookup = Date.now.addingTimeInterval(3.2)
                do {
                    let genre = try await GenreLookup.fetch(track, country: InnerTube.locale.gl)
                    guard !Task.isCancelled, !AppNetwork.isOfflineNow else { return }
                    if isCached(track.id) { genres.record(genre, for: track.id) }
                    failures = 0
                } catch {
                    if Task.isCancelled || AppNetwork.isOfflineNow { return }
                    // Service outages say nothing about the song or YouTube.
                    failures += 1
                    nextLookup = Date.now.addingTimeInterval(60)
                    if failures >= 2 { return }
                }
            }
        }
    }

    func pauseGenreLookup() {
        lookup?.cancel()
    }

    // MARK: Updates

    /// Reads what is on disk, away from the main thread.
    func load() async {
        let found = await Task.detached(priority: .utility) { AudioCache.scan() }.value
        var scanned: [String: Entry] = [:]
        for e in found {
            Self.add(e.key, track: e.track, bytes: e.bytes, used: e.used, pinned: e.pinned, sources: e.sources, to: &scanned)
        }
        // What came while the disk was read knows better.
        for (id, live) in entries {
            var e = scanned[id] ?? live
            e.track = live.track ?? e.track
            e.standard = live.standard ?? e.standard
            e.hq = live.hq ?? e.hq
            e.lastUsed = max(e.lastUsed, live.lastUsed)
            if !live.sources.isEmpty { e.sources = live.sources }
            scanned[id] = e
        }
        entries = scanned
        isLoaded = true
        genres.keepOnly(Set(entries.keys))
        describeFromQueue()
        // Within the limit, which may have been lowered; the covers of the
        // songs here kept, and only theirs.
        let tracks = entries.values.compactMap(\.track)
        Task.detached(priority: .utility) {
            AudioCache.trim()
            LyricsStore.trim()
            CoverStore.sweep(keeping: tracks)
            await CoverStore.save(tracks)
        }
        await describeUntitled()
        identifyGenres()
    }

    func didComplete(_ key: String, track: Track?, bytes: Int64, sources: [PlaySource]) {
        Self.add(key, track: track, bytes: bytes, used: .now, pinned: false, sources: sources, to: &entries)
        if let track { Self.keepCovers([track]) }
        identifyGenres()
    }

    func didDescribe(_ key: String, track: Track, played: Bool, sources: [PlaySource]) {
        let id = AudioStream.videoID(fromKey: key)
        guard entries[id] != nil else { return }
        entries[id]?.track = track
        if !sources.isEmpty { entries[id]?.sources = sources }
        if played { entries[id]?.lastUsed = .now }
    }

    /// Takes out every song but the one playing, and the covers and lyrics
    /// kept with them.
    func clear() {
        let before = entries
        entries = [:]
        // The one playing stays, at the quality it plays at.
        if let keep = AudioCache.clear(), var e = before[AudioStream.videoID(fromKey: keep)] {
            if keep.hasSuffix("~hq") { e.standard = nil } else { e.hq = nil }
            if e.standard != nil || e.hq != nil { entries[AudioStream.videoID(fromKey: keep)] = e }
        }
        CoverStore.clear()
        genres.keepOnly(Set(entries.keys))
        LyricsStore.shared.clear()
        Self.keepCovers(entries.values.compactMap(\.track))
    }

    private static func keepCovers(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        Task.detached(priority: .utility) { await CoverStore.save(tracks) }
    }

    /// Files trimmed, by key.
    func didRemove(_ keys: [String]) {
        for key in keys {
            let id = AudioStream.videoID(fromKey: key)
            guard var e = entries[id] else { continue }
            if key.hasSuffix("~hq") { e.hq = nil } else { e.standard = nil }
            entries[id] = e.standard == nil && e.hq == nil ? nil : e
        }
        if isLoaded { genres.keepOnly(Set(entries.keys)) }
    }

    /// Takes a song out of the cache, at both qualities.
    func remove(_ videoID: String) {
        AudioCache.remove(videoID)
        entries[videoID] = nil
        genres.keepOnly(Set(entries.keys))
    }

    private static func add(_ key: String, track: Track?, bytes: Int64, used: Date, pinned: Bool, sources: [PlaySource],
                            to entries: inout [String: Entry]) {
        let id = AudioStream.videoID(fromKey: key)
        var e = entries[id] ?? Entry()
        if key.hasSuffix("~hq") { e.hq = bytes } else { e.standard = bytes }
        e.track = track ?? e.track
        e.lastUsed = max(e.lastUsed, used)
        e.pinned = e.pinned || pinned
        // Both qualities' sources, the latest first.
        for source in sources.reversed() { e.sources = PlaySource.adding(source, to: e.sources) }
        entries[id] = e
    }

    /// Songs cached before they were kept with what they are, described
    /// from the queue the player kept, where it knows them: no request.
    private func describeFromQueue() {
        var known: [String: Track] = [:]
        for t in Player.shared.queue where known[t.id] == nil { known[t.id] = t }
        for (id, e) in entries where e.track == nil {
            guard let t = known[id] else { continue }
            describe(id, as: t)
        }
    }

    /// The rest of them, described by YouTube, fifty to a request: once,
    /// online, at launch or when the network comes back.
    func describeUntitled() async {
        guard isLoaded, !describing, !AppNetwork.shared.isOffline else { return }
        let ids = entries.filter { $0.value.track == nil }.map(\.key)
        guard !ids.isEmpty else { return }
        describing = true
        defer { describing = false }
        for start in stride(from: 0, to: ids.count, by: 50) {
            let batch = Array(ids[start ..< min(start + 50, ids.count)])
            guard let tracks = try? await YTMusic.tracks(ids: batch) else { return }
            for id in batch where entries[id]?.track == nil {
                // A music video's song may answer for it: listed by the
                // ID its audio is kept by.
                guard var t = tracks.first(where: { $0.id == id }) ?? tracks.first(where: { $0.videoID == id }),
                      !t.title.isEmpty
                else { continue }
                if t.id != id { (t.id, t.videoID) = (id, nil) }
                // On disk, whatever YouTube says of playing it now.
                t.unplayable = false
                describe(id, as: t)
            }
        }
        Self.keepCovers(entries.values.compactMap(\.track))
    }

    private func describe(_ id: String, as track: Track) {
        guard let e = entries[id] else { return }
        if e.standard != nil { AudioCache.describe(track, key: AudioStream.cacheKey(id, hq: false), played: false) }
        if e.hq != nil { AudioCache.describe(track, key: AudioStream.cacheKey(id, hq: true), played: false) }
        entries[id]?.track = track
    }
}
