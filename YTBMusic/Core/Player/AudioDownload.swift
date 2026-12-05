import AVFoundation
import Foundation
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
    private(set) var error: Error?
    private var have: [Bool] = []
    private var file: FileHandle?
    private var url: URL?
    /// Where the URL redirects to, once known: asked directly after.
    private var directURL: URL?
    private var gain = 0.0
    private var duration: TimeInterval?
    private var inFlight: Set<Int> = []
    private var retries: [Int: Int] = [:]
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
                // The idle ones go: their bytes are on disk.
                for (key, d) in registry where d.queue.sync(execute: { d.listeners.isEmpty && d.inFlight.isEmpty && d.waiters.isEmpty }) {
                    d.queue.async { d.closeFile() }
                    registry[key] = nil
                }
            }
            let d = AudioDownload(id: id)
            registry[id] = d
            return d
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
            retries = [:]
            gain = stream.gain
            duration = stream.duration
            if size == 0, let s = stream.size, s > 0 { open(size: s) }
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
    /// song's end), once they have all come: nil if the download fails.
    func whenAvailable(from offset: Int64, length: Int, _ done: @escaping (Data?) -> Void) {
        if let data = exactly(from: offset, length: length) {
            return done(data)
        }
        if error != nil {
            return done(nil)
        }
        waiters.append((offset, length, done))
        want(offset: offset)
    }

    private func exactly(from offset: Int64, length: Int) -> Data? {
        guard size > 0 else { return nil }
        let wanted = Int(min(Int64(length), size - offset))
        guard wanted > 0, let data = available(from: offset, max: wanted), data.count == wanted else { return nil }
        return data
    }

    private func serveWaiters() {
        guard !waiters.isEmpty else { return }
        let failed = error != nil
        var still: [(from: Int64, length: Int, done: (Data?) -> Void)] = []
        for w in waiters {
            if let data = exactly(from: w.from, length: w.length) {
                w.done(data)
            } else if failed {
                w.done(nil)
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
        guard url != nil, error == nil, size > 0 else { return }
        while inFlight.count < 2, let c = nextChunk() { fetch(c) }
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
        let task = Self.session.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            self.queue.async { self.finished(c, start: start, length: end - start + 1, data, resp as? HTTPURLResponse, err) }
        }
        task.priority = c == cursor ? URLSessionTask.highPriority : URLSessionTask.defaultPriority
        task.resume()
    }

    private func finished(_ c: Int, start: Int64, length: Int64, _ data: Data?, _ resp: HTTPURLResponse?, _ err: Error?) {
        inFlight.remove(c)
        guard file != nil else { return }
        let status = resp?.statusCode ?? 0
        if let data, status == 206, Int64(data.count) == length {
            if directURL == nil, let final = resp?.url, final.host != url?.host { directURL = final }
            write(data, at: start)
            have[c] = true
            retries[c] = nil
            saveMeta()
            if isComplete { completed() }
        } else if let data, status == 200, Int64(data.count) == size {
            // The whole of it, the range ignored.
            write(data, at: 0)
            have = Array(repeating: true, count: have.count)
            saveMeta()
            completed()
        } else if status == 403 || status == 410 {
            // The URL expired: the player asks for another.
            error = MusicError.unavailable("音频地址已过期")
        } else {
            retries[c, default: 0] += 1
            directURL = nil
            if retries[c, default: 0] > 3 {
                error = err ?? MusicError.http(status, nil)
            }
        }
        #if DEBUG
        if error != nil { print("[dl] \(id) chunk \(c) status \(status) \(error.map { "\($0)" } ?? "")") }
        #endif
        notify()
        pump()
    }

    private func notify() {
        serveWaiters()
        for f in listeners.values { f() }
    }

    // MARK: Disk

    private struct Meta: Codable {
        var size: Int64
        var gain: Double
        var duration: TimeInterval?
        var chunks: [Bool]
    }

    private func open(size: Int64) {
        let fileURL = AudioCache.fileURL(id)
        let count = Int((size + Self.chunkSize - 1) / Self.chunkSize)
        var kept = Array(repeating: false, count: count)
        if let data = try? Data(contentsOf: AudioCache.metaURL(id)),
           let meta = try? JSONDecoder().decode(Meta.self, from: data),
           meta.size == size, meta.chunks.count == count,
           FileManager.default.fileExists(atPath: fileURL.path) {
            kept = meta.chunks
        } else {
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
        AudioCache.touch(id)
    }

    private func write(_ data: Data, at offset: Int64) {
        do {
            try file?.seek(toOffset: UInt64(offset))
            try file?.write(contentsOf: data)
        } catch {
            self.error = error
        }
    }

    private func saveMeta() {
        let meta = Meta(size: size, gain: gain, duration: duration, chunks: have)
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: AudioCache.metaURL(id), options: .atomic)
        }
    }

    private func completed() {
        try? file?.synchronize()
        DispatchQueue.global(qos: .utility).async { AudioCache.trim() }
    }

    private func closeFile() {
        try? file?.close()
        file = nil
    }

    /// The song as played from disk, if all of it is there.
    fileprivate static func completeStream(_ id: String) -> AudioStream? {
        guard let data = try? Data(contentsOf: AudioCache.metaURL(id)),
              let meta = try? JSONDecoder().decode(Meta.self, from: data),
              !meta.chunks.isEmpty, !meta.chunks.contains(false),
              FileManager.default.fileExists(atPath: AudioCache.fileURL(id).path)
        else { return nil }
        AudioCache.touch(id)
        return AudioStream(url: AudioCache.fileURL(id), expires: .distantFuture, gain: meta.gain, duration: meta.duration,
                           size: meta.size, hq: id.hasSuffix("~hq"), key: id)
    }
}

/// Songs on disk, the least lately played going first past the limit.
enum AudioCache {
    static let limit: Int64 = 800 << 20

    static let directory: URL = {
        let dir = URL.cachesDirectory.appending(path: "audio", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func fileURL(_ id: String) -> URL { directory.appending(path: "\(id).m4a") }
    static func metaURL(_ id: String) -> URL { directory.appending(path: "\(id).json") }

    /// The song as played from disk, if all of it is there.
    static func complete(_ id: String) -> AudioStream? { AudioDownload.completeStream(id) }

    static func touch(_ id: String) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL(id).path)
    }

    static func trim() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        let songs = files.filter { $0.pathExtension == "m4a" }.compactMap { u -> (URL, Date, Int64)? in
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
            return (u, v.contentModificationDate ?? .distantPast, Int64(v.totalFileAllocatedSize ?? 0))
        }.sorted { $0.1 < $1.1 }
        var total = songs.reduce(0) { $0 + $1.2 }
        for (u, _, bytes) in songs where total > limit {
            try? fm.removeItem(at: u)
            try? fm.removeItem(at: u.deletingPathExtension().appendingPathExtension("json"))
            total -= bytes
        }
    }

    /// How much the cache holds, in bytes.
    static func usage() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
