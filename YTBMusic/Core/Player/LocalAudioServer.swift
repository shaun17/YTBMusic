import Foundation
import Network

/// Serves songs to the player as HLS from 127.0.0.1, out of their downloads.
///
/// YouTube's audio is fragmented MP4, which AVPlayer reads to its end before
/// it plays a note: the whole song comes in before the sound starts. The
/// file's index (sidx) says where each fragment is and how long it plays,
/// which is all an HLS playlist needs; as HLS, the player starts on the
/// first fragment, ten seconds of sound, and seeks to any other at once.
///
/// `GET /<videoId>/index.m3u8` is the playlist; `GET /<videoId>/audio.mp4`
/// with a Range header, the song's bytes, waited for until they come.
final class LocalAudioServer: @unchecked Sendable {
    static let shared = LocalAudioServer()

    private let queue = DispatchQueue(label: "local-audio-server")
    private var listener: NWListener?
    private var port: UInt16?
    private var waiting: [CheckedContinuation<UInt16?, Never>] = []

    private init() {}

    /// Where the player finds a song, once the server listens.
    func playlistURL(for id: String) async -> URL? {
        guard let port = await ready() else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/\(id)/index.m3u8")
    }

    /// Whether a URL given out before is still served.
    func serves(_ url: URL) async -> Bool {
        guard let port = url.port else { return false }
        return await Self.answers(port)
    }

    /// The port, listened on. An app suspended in the background loses its
    /// sockets and may not be told: every song would then fail in turn, so
    /// the port is tried before it is given out.
    private func ready() async -> UInt16? {
        if let port = queue.sync(execute: { port }), await !Self.answers(Int(port)) {
            #if DEBUG
            Player.log("local server gone from port \(port), listening again")
            #endif
            queue.sync {
                guard self.port == port else { return }
                listener?.cancel()
                listener = nil
                self.port = nil
            }
        }
        return await withCheckedContinuation { c in
            queue.async { [self] in
                if let port {
                    c.resume(returning: port)
                    return
                }
                waiting.append(c)
                if listener == nil { start() }
            }
        }
    }

    private static func answers(_ port: Int) async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return (try? await session.data(from: URL(string: "http://127.0.0.1:\(port)/")!)) != nil
    }

    private func start() {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else {
            resumeWaiting(nil)
            return
        }
        listener = l
        l.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            #if DEBUG
            self.debugConnections.removeAll { $0.state == .cancelled }
            self.debugConnections.append(conn)
            #endif
            conn.start(queue: self.queue)
            self.receive(conn, buffer: Data())
        }
        l.stateUpdateHandler = { [weak self, weak l] state in
            // One given up for another says nothing of the other.
            guard let self, let l, l === self.listener else { return }
            switch state {
            case .ready:
                self.port = l.port?.rawValue
                self.resumeWaiting(self.port)
            case .failed, .cancelled, .waiting:
                // Suspended too long, most often: listen again on the next ask.
                l.cancel()
                self.listener = nil
                self.port = nil
                self.resumeWaiting(nil)
            default:
                break
            }
        }
        l.start(queue: queue)
    }

    #if DEBUG
    private var debugConnections: [NWConnection] = []

    /// Loses its sockets as an app suspended does, told nothing of it.
    func debugLose() {
        queue.sync {
            listener?.stateUpdateHandler = nil
            listener?.cancel()
            for c in debugConnections { c.cancel() }
            debugConnections = []
        }
    }
    #endif

    private func resumeWaiting(_ port: UInt16?) {
        let w = waiting
        waiting = []
        for c in w { c.resume(returning: port) }
    }

    // MARK: HTTP

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self)
                let rest = Data(buf[end.upperBound...])
                self.respond(conn, to: head) {
                    self.receive(conn, buffer: rest)
                }
            } else if isComplete || error != nil {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    private func respond(_ conn: NWConnection, to head: String, then next: @escaping @Sendable () -> Void) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET" else {
            return send(conn, status: "400 Bad Request", headers: [:], body: Data(), then: next)
        }
        let path = parts[1].split(separator: "/").map(String.init)
        guard path.count == 2 else {
            return send(conn, status: "404 Not Found", headers: [:], body: Data(), then: next)
        }
        #if DEBUG
        if DebugFaults.audioRefused {
            return send(conn, status: "503 Service Unavailable", headers: [:], body: Data(), then: next)
        }
        #endif
        let download = AudioDownload.shared(path[0])
        let range = lines.dropFirst().first { $0.lowercased().hasPrefix("range:") }

        switch path[1] {
        case "index.m3u8":
            download.queue.async {
                download.whenAvailable(from: 0, length: 64 * 1024) { [self] header in
                    guard let header, let playlist = Self.playlist(header: header) else {
                        return send(conn, status: "404 Not Found", headers: [:], body: Data(), then: next)
                    }
                    send(conn, status: "200 OK", headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: Data(playlist.utf8), then: next)
                }
            }
        case "audio.mp4":
            download.queue.async {
                let size = download.size
                guard size > 0 else {
                    return self.send(conn, status: "404 Not Found", headers: [:], body: Data(), then: next)
                }
                var (from, to) = (Int64(0), size - 1)
                if let range, let spec = range.split(separator: "=").last {
                    let ends = spec.split(separator: "-", omittingEmptySubsequences: false)
                    from = Int64(ends.first ?? "") ?? 0
                    if ends.count > 1, let last = Int64(ends[1]) { to = min(last, size - 1) }
                }
                guard from <= to else {
                    return self.send(conn, status: "416 Range Not Satisfiable", headers: ["Content-Range": "bytes */\(size)"], body: Data(), then: next)
                }
                download.whenAvailable(from: from, length: Int(to - from + 1)) { [self] data in
                    guard let data else {
                        // The download failed: the player gets an error, and asks for a new URL.
                        return send(conn, status: "503 Service Unavailable", headers: [:], body: Data(), then: next)
                    }
                    send(conn, status: "206 Partial Content", headers: [
                        "Content-Type": "video/mp4",
                        "Content-Range": "bytes \(from)-\(to)/\(size)",
                        "Accept-Ranges": "bytes",
                    ], body: data, then: next)
                }
            }
        default:
            send(conn, status: "404 Not Found", headers: [:], body: Data(), then: next)
        }
    }

    private func send(_ conn: NWConnection, status: String, headers: [String: String], body: Data, then next: @escaping @Sendable () -> Void) {
        var head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: keep-alive\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { error in
            if error == nil { next() } else { conn.cancel() }
        })
    }

    // MARK: Playlist

    /// An HLS playlist of a fragmented MP4's fragments, read from its index
    /// (sidx) among the first bytes: the init section is what comes before
    /// the index, each fragment a byte range of the same file.
    static func playlist(header: Data) -> String? {
        let b = [UInt8](header)
        func u32(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        var off = 0
        var sidx: Int?
        while off + 8 <= b.count {
            let size = u32(off)
            if b[off + 4] == 0x73, b[off + 5] == 0x69, b[off + 6] == 0x64, b[off + 7] == 0x78 { // "sidx"
                sidx = off
                break
            }
            guard size >= 8 else { return nil }
            off += size
        }
        guard let s = sidx, s + 32 <= b.count else { return nil }
        let sidxSize = u32(s)
        guard s + sidxSize <= b.count else { return nil }
        let version = b[s + 8]
        let timescale = Double(u32(s + 16))
        var p: Int
        var firstOffset: Int
        if version == 0 {
            firstOffset = u32(s + 24)
            p = s + 28
        } else {
            firstOffset = u32(s + 32) // the low half of a 64-bit offset
            p = s + 36
        }
        let count = u16(p + 2)
        p += 4
        guard timescale > 0, count > 0, p + count * 12 <= b.count else { return nil }

        var segments: [(duration: Double, size: Int, offset: Int)] = []
        var at = s + sidxSize + firstOffset
        for _ in 0..<count {
            let ref = u32(p)
            let size = ref & 0x7fff_ffff
            let duration = Double(u32(p + 4)) / timescale
            p += 12
            guard ref >> 31 == 0 else { return nil } // an index of indexes: not here
            segments.append((duration, size, at))
            at += size
        }
        let target = Int((segments.map(\.duration).max() ?? 10).rounded(.up))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-MAP:URI=\"audio.mp4\",BYTERANGE=\"\(s)@0\"",
        ]
        for seg in segments {
            lines.append(String(format: "#EXTINF:%.5f,", seg.duration))
            lines.append("#EXT-X-BYTERANGE:\(seg.size)@\(seg.offset)")
            lines.append("audio.mp4")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }
}
