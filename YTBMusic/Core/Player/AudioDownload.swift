import AVFoundation
import Foundation
import Synchronization
import UniformTypeIdentifiers

/// A song's audio coming into the cache in chunks of half a megabyte, and
/// read as it comes: by the player, through `LocalAudioServer`, or by
/// nobody yet, when the next song is fetched ahead.
///
/// The player could stream the URL itself, but it opens connections of its
/// own for its every range, each through googlevideo's redirect and a TLS
/// handshake: seconds before the first sound. Here the redirect is followed
/// once, the connection kept, and what came stays on disk.
///
/// All of its state is on `queue`.
final class AudioDownload: @unchecked Sendable {
    static let chunkSize: Int64 = 512 * 1024

    let id: String
    let queue: DispatchQueue

    private(set) var size: Int64 = 0
    /// Why the song stopped coming in: the player, told, finds it another
    /// address, and reads wait for it till then.
    private(set) var error: Error? {
        didSet {
            guard oldValue == nil, let error else { return }
            let (key, came) = (id, came)
            Task { @MainActor in Player.shared.downloadBroke(key, error, cameSome: came) }
        }
    }
    /// Something came from the address it has now.
    private var came = false
    private var have: [Bool] = []
    private var file: FileHandle?
    private var url: URL?
    /// Where the URL redirects to, once known: asked directly after.
    private var directURL: URL?
    private var gain = 0.0
    private var duration: TimeInterval?
    /// The song, as the player knows it: kept with the audio, to list it
    /// among the cached when offline.
    private var track: Track?
    private var pinned: Bool?
    private var sources: [PlaySource] = []
    private var inFlight: Set<Int> = []
    /// Up by one as the file starts over: what was asked for before is dropped.
    private var generation = 0
    private var retries: [Int: Int] = [:]
    /// Seconds waited after the network failed, before asking again: up to 8.
    private var backoff: TimeInterval = 0
    /// Nothing asked before then, the network having failed.
    private var resumeAt: DispatchTime?
    /// The index was told the song is all here.
    private var announced = false
    /// The chunk a reader wants next; with one, the whole song comes in.
    private var cursor: Int?
    /// Chunks to fetch with nobody reading.
    private var prefetchUntil = 0
    private var listeners: [UUID: () -> Void] = [:]
    /// Reads waiting for their bytes.
    private var waiters: [(from: Int64, length: Int, done: (Data?) -> Void)] = []

    private init(id: String) {
        self.id = id
        queue = DispatchQueue(label: "audio.\(id)")
    }

    // MARK: Registry

    private static let lock = NSLock()
    nonisolated(unsafe) private static var registry: [String: AudioDownload] = [:]

    static func shared(_ id: String) -> AudioDownload {
        lock.withLock {
            if let d = registry[id] { return d }
            if registry.count >= 12 {
                // The idle ones go: their bytes are on disk. Not the one
                // playing, idle between two reads of the player's: the next
                // would find nothing, which AVPlayer takes for the song's end.
                let playing = AudioCache.playingKey
                for (key, d) in registry where key != playing && d.queue.sync(execute: { d.listeners.isEmpty && d.inFlight.isEmpty && d.waiters.isEmpty }) {
                    d.queue.async { d.closeFile() }
                    registry[key] = nil
                }
            }
            let d = AudioDownload(id: id)
            registry[id] = d
            return d
        }
    }

    /// Takes the download for id out of the registry, made if there was
    /// none: what asks for id next gets a new one.
    fileprivate static func take(_ id: String) -> AudioDownload {
        lock.withLock {
            let d = registry[id] ?? AudioDownload(id: id)
            registry[id] = nil
            return d
        }
    }

    /// The songs being read or fetched: not to be trimmed from under them.
    /// Not to be called on a download's queue.
    static func busyKeys() -> Set<String> {
        let all = lock.withLock { registry }
        return Set(all.compactMap { key, d in
            d.queue.sync { d.listeners.isEmpty && d.inFlight.isEmpty && d.waiters.isEmpty } ? nil : key
        })
    }

    /// The network is back: what waited for it goes on.
    static func resumeAll() {
        let all = lock.withLock { Array(registry.values) }
        for d in all {
            d.queue.async {
                d.resumeAt = nil
                d.backoff = 0
                d.pump()
            }
        }
    }

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": InnerTube.userAgent]
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    // MARK: Setup

    /// Points the download at a stream, the song's first or a fresh one
    /// for an expired URL: what came already stays.
    func configure(_ stream: AudioStream) {
        queue.async { [self] in
            url = stream.url
            directURL = nil
            error = nil
            came = false
            retries = [:]
            backoff = 0
            resumeAt = nil
            gain = stream.gain
            duration = stream.duration
            if let s = stream.size, s > 0, s != size, !isComplete {
                // Another size is another encoding: its bytes don't go on
                // from those that came.
                if size > 0 { startOver() }
                open(size: s)
            }
            serveWaiters()
            pump()
        }
    }

    /// Fetches the first n chunks with nobody reading yet.
    func prefetch(chunks n: Int) {
        queue.async { [self] in
            prefetchUntil = max(prefetchUntil, n)
            pump()
        }
    }

    /// Keeps the song's title, artists and cover with its audio, on disk
    /// already or once it is, and where it was played from, if from
    /// anywhere, with what it was played from before; `played`, as it plays.
    func describe(_ track: Track, played: Bool = true, from source: PlaySource? = nil) {
        queue.async { [self] in
            self.track = track
            if file != nil {
                sources = PlaySource.adding(source, to: sources)
                saveMeta()
                if isComplete { Self.indexDescribed(id, track, played, sources) }
            } else if var meta = AudioCache.readMeta(id) {
                meta.track = track
                meta.sources = PlaySource.adding(source, to: meta.sources ?? [])
                sources = meta.sources ?? []
                AudioCache.writeMeta(meta, id)
                if meta.isComplete { Self.indexDescribed(id, track, played, sources) }
            }
        }
    }

    private static func indexDescribed(_ key: String, _ track: Track, _ played: Bool, _ sources: [PlaySource]) {
        Task { @MainActor in AudioCacheIndex.shared.didDescribe(key, track: track, played: played, sources: sources) }
    }

    func observe(_ f: @escaping () -> Void) -> UUID {
        let token = UUID()
        queue.async { self.listeners[token] = f }
        return token
    }

    func stopObserving(_ token: UUID) {
        queue.async { self.listeners[token] = nil }
    }

    // MARK: Reading (on queue)

    /// The bytes from offset that have come, at most max of them.
    func available(from offset: Int64, max: Int) -> Data? {
        guard let file, offset < size else { return nil }
        let c = Int(offset / Self.chunkSize)
        guard have[c] else { return nil }
        // As far as the chunks run on unbroken.
        var end = Int64(c + 1) * Self.chunkSize
        var next = c + 1
        while next < have.count, have[next], end - offset < Int64(max) {
            end += Self.chunkSize
            next += 1
        }
        let length = Int(min(min(end, size) - offset, Int64(max)))
        do {
            try file.seek(toOffset: UInt64(offset))
            return try file.read(upToCount: length)
        } catch {
            return nil
        }
    }

    /// A reader wants the bytes from offset next.
    func want(offset: Int64) {
        guard size > 0 else { return }
        cursor = min(Int(offset / Self.chunkSize), have.count - 1)
        pump()
    }

    var isComplete: Bool { !have.isEmpty && !have.contains(false) }

    /// Hands over the bytes from offset, as many as length (fewer at the
    /// song's end), once they have all come: nil if the song is given up.
    /// A read failed would stop the player for good, though the song went on
    /// coming a moment later.
    func whenAvailable(from offset: Int64, length: Int, _ done: @escaping (Data?) -> Void) {
        if let data = exactly(from: offset, length: length) {
            return done(data)
        }
        waiters.append((offset, length, done))
        want(offset: offset)
    }

    /// The player stopped waiting for the song: so do its reads.
    func giveUp() {
        queue.async { [self] in
            let waiting = waiters
            waiters = []
            for w in waiting { w.done(nil) }
        }
    }

    private func exactly(from offset: Int64, length: Int) -> Data? {
        guard size > 0 else { return nil }
        let wanted = Int(min(Int64(length), size - offset))
        guard wanted > 0, let data = available(from: offset, max: wanted), data.count == wanted else { return nil }
        return data
    }

    private func serveWaiters() {
        guard !waiters.isEmpty else { return }
        var still: [(from: Int64, length: Int, done: (Data?) -> Void)] = []
        for w in waiters {
            if let data = exactly(from: w.from, length: w.length) {
                w.done(data)
            } else {
                still.append(w)
            }
        }
        waiters = still
        // What the earliest waiting read needs comes first.
        if let first = still.min(by: { $0.from < $1.from }), !have.isEmpty {
            cursor = min(Int(first.from / Self.chunkSize), have.count - 1)
        }
    }

    // MARK: Fetching

    private func pump() {
        // Offline, what is wanted waits: the network's return resumes it.
        guard url != nil, error == nil, size > 0, !AppNetwork.isOfflineNow else { return }
        if let resumeAt, resumeAt > .now() { return }
        resumeAt = nil
        while inFlight.count < 2, let c = nextChunk() { fetch(c) }
    }

    /// Asks for nothing more till then.
    private func pump(in seconds: TimeInterval) {
        resumeAt = .now() + seconds
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.pump() }
    }

    private func nextChunk() -> Int? {
        let n = have.count
        let free = { (c: Int) in !self.have[c] && !self.inFlight.contains(c) }
        if let cursor {
            // From where it is read on, then what it skipped, so the
            // cache ends up with all of it.
            if let c = (cursor..<n).first(where: free) { return c }
            if let c = (0..<cursor).first(where: free) { return c }
        }
        return (0..<min(prefetchUntil, n)).first(where: free)
    }

    private func fetch(_ c: Int) {
        guard let base = directURL ?? url else { return }
        let start = Int64(c) * Self.chunkSize
        let end = min(size, start + Self.chunkSize) - 1
        var req = URLRequest(url: base)
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        inFlight.insert(c)
        let asked = generation
        let source = url
        #if DEBUG
        if let (seconds, resp, err) = DebugFaults.audioFailure(chunk: c, base) {
            queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, asked == self.generation else { return }
                self.finished(c, start: start, length: end - start + 1, nil, resp, err, from: source)
            }
            return
        }
        #endif
        let task = Self.session.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            self.queue.async {
                guard asked == self.generation else { return }
                self.finished(c, start: start, length: end - start + 1, data, resp as? HTTPURLResponse, err, from: source)
            }
        }
        task.priority = c == cursor ? URLSessionTask.highPriority : URLSessionTask.defaultPriority
        task.resume()
    }

    private func finished(_ c: Int, start: Int64, length: Int64, _ data: Data?, _ resp: HTTPURLResponse?, _ err: Error?, from source: URL?) {
        inFlight.remove(c)
        guard file != nil else { return }
        let status = resp?.statusCode ?? 0
        // Answered from another site than the stream's: a captive Wi-Fi.
        let foreign = resp?.url.map { $0.site != url?.site } ?? false
        if let data, status == 206, Int64(data.count) == length, !foreign {
            if directURL == nil, let final = resp?.url, final.host != url?.host { directURL = final }
            // Not written (the disk full, say), it didn't come: `error` is set.
            if write(data, at: start) {
                have[c] = true
                came = true
                retries[c] = nil
                backoff = 0
                saveMeta()
                if isComplete { completed() }
            }
        } else if let data, status == 200, Int64(data.count) == size, !foreign {
            // The whole of it, the range ignored.
            if write(data, at: 0) {
                have = Array(repeating: true, count: have.count)
                came = true
                saveMeta()
                completed()
            }
        } else if source != url {
            // Asked of an address replaced meanwhile: asked again of the new.
        } else if foreign || err?.isNetworkFailure == true {
            // The network, not the song: asked again in a while, or once the
            // network is back, the tries not counted.
            AppNetwork.report(foreign ? MusicError.captive : err ?? MusicError.captive)
            directURL = nil
            backoff = min(max(backoff * 2, 1), 8)
            pump(in: backoff)
        } else if status == 403 || status == 410 {
            // The URL expired, or was another network's: the player asks
            // for another.
            error = MusicError.http(status, nil)
        } else {
            // The server's trouble: asked again a few times over some
            // seconds, then of another address.
            let tries = retries[c, default: 0]
            retries[c] = tries + 1
            directURL = nil
            if tries < 4 {
                pump(in: Patience.wait(after: tries))
            } else {
                error = err ?? MusicError.http(status, nil)
            }
        }
        notify()
        pump()
    }

    private func notify() {
        serveWaiters()
        for f in listeners.values { f() }
    }

    // MARK: Disk

    private func open(size: Int64) {
        let fileURL = AudioCache.fileURL(id)
        let count = Int((size + Self.chunkSize - 1) / Self.chunkSize)
        var kept = Array(repeating: false, count: count)
        var isNew = false
        if let meta = AudioCache.readMeta(id),
           meta.size == size, meta.chunks.count == count,
           FileManager.default.fileExists(atPath: fileURL.path) {
            kept = meta.chunks
            track = track ?? meta.track
            pinned = meta.pinned
            sources = meta.sources ?? []
        } else {
            isNew = true
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forUpdating: fileURL) else {
            error = MusicError.unavailable("无法写入缓存")
            return
        }
        try? handle.truncate(atOffset: UInt64(size))
        file = handle
        self.size = size
        have = kept
        announced = isComplete
        // What was noted of another file doesn't hold for this one.
        if isNew { saveMeta() }
        AudioCache.touch(id)
    }

    /// Whether the bytes are in the file: `error` says why not.
    private func write(_ data: Data, at offset: Int64) -> Bool {
        guard let file else { return false }
        do {
            try file.seek(toOffset: UInt64(offset))
            try file.write(contentsOf: data)
            return true
        } catch {
            self.error = error
            return false
        }
    }

    /// Lets go of what came, for a stream it doesn't belong to: the reads
    /// waiting for it fail, and requests on their way are dropped.
    private func startOver() {
        generation += 1
        inFlight = []
        cursor = nil
        closeFile()
        size = 0
        have = []
        let waiting = waiters
        waiters = []
        for w in waiting { w.done(nil) }
    }

    private func saveMeta() {
        let meta = AudioCache.Meta(size: size, gain: gain, duration: duration, chunks: have, track: track, pinned: pinned,
                                   sources: sources.isEmpty ? nil : sources)
        AudioCache.writeMeta(meta, id)
    }

    private func completed() {
        try? file?.synchronize()
        if !announced {
            announced = true
            let (key, track, bytes, sources) = (id, track, size, sources)
            Task { @MainActor in AudioCacheIndex.shared.didComplete(key, track: track, bytes: bytes, sources: sources) }
        }
        DispatchQueue.global(qos: .utility).async { AudioCache.trim() }
    }

    private func closeFile() {
        try? file?.close()
        file = nil
    }

    /// Lets go of the song, taken out of the cache: its files go, and the
    /// reads waiting for it fail.
    fileprivate func discard() {
        closeFile()
        url = nil
        let waiting = waiters
        waiters = []
        for w in waiting { w.done(nil) }
        try? FileManager.default.removeItem(at: AudioCache.fileURL(id))
        try? FileManager.default.removeItem(at: AudioCache.metaURL(id))
    }

    /// The song as played from disk, if all of it is there.
    fileprivate static func completeStream(_ id: String) -> AudioStream? {
        guard let meta = AudioCache.readMeta(id), meta.isComplete,
              FileManager.default.fileExists(atPath: AudioCache.fileURL(id).path)
        else { return nil }
        AudioCache.touch(id)
        return AudioStream(url: AudioCache.fileURL(id), expires: .distantFuture, gain: meta.gain, duration: meta.duration,
                           size: meta.size, hq: id.hasSuffix("~hq"), key: id)
    }
}

/// Songs on disk, the least lately played going first past the limit.
enum AudioCache {
    /// As chosen in Settings: 2 GB unless another.
    static var limit: Int64 {
        let mb = UserDefaults.standard.integer(forKey: limitKey)
        return Int64(mb > 0 ? mb : defaultLimitMB) << 20
    }

    /// What the player plays: never trimmed nor cleared.
    private static let playing = Mutex<String?>(nil)

    static func setPlaying(_ key: String?) {
        playing.withLock { $0 = key }
    }

    fileprivate static var playingKey: String? { playing.withLock { $0 } }

    /// A song all on disk, as the index lists it.
    struct Entry: Sendable {
        var key: String
        var track: Track?
        var bytes: Int64
        var used: Date
        var pinned: Bool
        var sources: [PlaySource]
    }

    /// In Application Support, out of backups: moved there from Caches,
    /// where it was before, the first time it is asked for.
    static let directory: URL = {
        OfflineStore.move(URL.cachesDirectory.appending(path: "audio", directoryHint: .isDirectory), into: "audio")
        return OfflineStore.directory("audio")
    }()

    static func fileURL(_ id: String) -> URL { directory.appending(path: "\(id).m4a") }
    static func metaURL(_ id: String) -> URL { directory.appending(path: "\(id).json") }

    static func readMeta(_ id: String) -> Meta? {
        guard let data = try? Data(contentsOf: metaURL(id)) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }

    static func writeMeta(_ meta: Meta, _ id: String) {
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: metaURL(id), options: .atomic)
        }
    }

    /// The song as played from disk, if all of it is there.
    static func complete(_ id: String) -> AudioStream? { AudioDownload.completeStream(id) }

    /// A song all on disk at either quality, 256 kbps first: played from
    /// there whatever quality is asked for, as it costs nothing.
    static func bestComplete(_ videoID: String) -> AudioStream? {
        complete(AudioStream.cacheKey(videoID, hq: true)) ?? complete(AudioStream.cacheKey(videoID, hq: false))
    }

    /// Keeps track with the song kept at key; `played`, as it plays, which
    /// makes it the latest played.
    static func describe(_ track: Track, key: String, played: Bool = true, from source: PlaySource? = nil) {
        AudioDownload.shared(key).describe(track, played: played, from: source)
    }

    /// Takes a song out, at both qualities.
    static func remove(_ videoID: String) {
        discard([AudioStream.cacheKey(videoID, hq: false), AudioStream.cacheKey(videoID, hq: true)])
    }

    /// The songs all on disk.
    static func scan() -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { u -> Entry? in
            let key = u.deletingPathExtension().lastPathComponent
            guard let meta = readMeta(key), meta.isComplete,
                  let v = try? fileURL(key).resourceValues(forKeys: [.contentModificationDateKey])
            else { return nil }
            return Entry(key: key, track: meta.track, bytes: meta.size,
                         used: v.contentModificationDate ?? .distantPast, pinned: meta.pinned ?? false,
                         sources: meta.sources ?? [])
        }
    }

    static func touch(_ id: String) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL(id).path)
    }

    /// Brings the cache within its limit (see `evictions`). Off the main
    /// thread, and off any download's queue.
    static func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        let files = urls.filter { $0.pathExtension == "m4a" }.compactMap { u -> CachedFile? in
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
            let key = u.deletingPathExtension().lastPathComponent
            let meta = readMeta(key)
            return CachedFile(key: key, bytes: Int64(v.totalFileAllocatedSize ?? 0), modified: v.contentModificationDate ?? .distantPast,
                              complete: meta?.isComplete ?? false, pinned: meta?.pinned ?? false)
        }
        var protected = AudioDownload.busyKeys()
        if let key = playing.withLock({ $0 }) { protected.insert(key) }
        let gone = evictions(files, limit: limit, protected: protected, now: .now)
        guard !gone.isEmpty else { return }
        discard(gone)
        Task { @MainActor in AudioCacheIndex.shared.didRemove(gone) }
    }

    /// Takes the songs at keys out: their downloads let go, their files gone.
    private static func discard(_ keys: [String]) {
        for key in keys {
            let d = AudioDownload.take(key)
            d.queue.async { d.discard() }
        }
    }

    /// How much the cache holds, in bytes, half-fetched songs too.
    static func usage() -> Int64 { OfflineStore.usage(of: directory) }

    /// Takes out every song but the one playing; returns its key.
    @discardableResult
    static func clear() -> String? {
        let keep = playing.withLock { $0 }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var keys = Set(files.map { $0.deletingPathExtension().lastPathComponent })
        if let keep { keys.remove(keep) }
        discard(Array(keys))
        return keep
    }
}
