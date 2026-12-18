#if DEBUG
import Foundation
import Synchronization

/// Failures made on purpose, to see the app through a bad moment on a
/// good network: the next API requests time out, the next probes find
/// nothing. Armed by a debug scene.
enum DebugFaults {
    private static let left = Mutex<(requests: Int, probes: Int)>((0, 0))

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
