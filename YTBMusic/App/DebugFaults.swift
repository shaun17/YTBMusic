#if DEBUG
import Foundation
import Synchronization

/// Failures made on purpose, to see the app through a bad moment on a
/// good network: the next API requests time out, the next probes find
/// nothing. Armed by a debug scene.
enum DebugFaults {
    private static let left = Mutex<(requests: Int, probes: Int)>((0, 0))

    /// Exercise anonymous fallback and its visitor refresh without signing out.
    private static let refuseVisitor = Mutex(ProcessInfo.processInfo.arguments.contains("-refuseVisitorOnce"))

    static func playerFailure(signed: Bool) -> (Int, String)? {
        let code: Int? = refusals.withLock { r in
            guard r.left > 0 else { return nil }
            r.left -= 1
            return r.code
        }
        if let code { return (code, "UNAVAILABLE") }
        if signed {
            return ProcessInfo.processInfo.arguments.contains("-rejectAccountPlayer") ? (500, "INTERNAL") : nil
        }
        return refuseVisitor.withLock { refuse in
            guard refuse else { return nil }
            refuse = false
            return (400, "FAILED_PRECONDITION")
        }
    }

    /// The next requests for a song's address answered with an HTTP status.
    private static let refusals = Mutex<(code: Int, left: Int)>((0, 0))
    static func refusePlayer(_ code: Int, times: Int) { refusals.withLock { $0 = (code, times) } }

    /// What a song's bytes meet past its first megabyte, a minute in.
    enum AudioFault { case none, status(Int), lost }
    private static let audioFault = Mutex(AudioFault.none)
    static func breakAudio(_ f: AudioFault) { audioFault.withLock { $0 = f } }

    static func audioFailure(chunk c: Int, _ url: URL) -> (after: TimeInterval, HTTPURLResponse?, Error?)? {
        guard c >= 2 else { return nil }
        switch audioFault.withLock({ $0 }) {
        case .none: return nil
        case .status(let code): return (0.1, HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil), nil)
        case .lost: return (0.1, nil, URLError(.networkConnectionLost))
        }
    }

    private static let refusesAudio = Mutex(false)

    /// Every song's address resolves, and none of its audio comes.
    static func refuseAudio(_ on: Bool) { refusesAudio.withLock { $0 = on } }
    static var audioRefused: Bool { refusesAudio.withLock { $0 } }

    static func arm(requests: Int, probes: Int) {
        left.withLock { $0 = (requests, probes) }
    }

    /// Whether this API request is to fail.
    static func failsRequest() -> Bool {
        left.withLock { l in
            guard l.requests > 0 else { return false }
            l.requests -= 1
            return true
        }
    }

    /// Whether this probe is to fail.
    static func failsProbe() -> Bool {
        left.withLock { l in
            guard l.probes > 0 else { return false }
            l.probes -= 1
            return true
        }
    }
}
#endif
