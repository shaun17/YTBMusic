import Foundation

/// How long trouble that passes is waited out: what failed is asked for
/// again after a wait, longer each time, for half a minute in all.
enum Patience {
    #if DEBUG
    /// `-patience <seconds>`: less of it, not to wait so long for a test.
    static let total: TimeInterval = {
        let s = UserDefaults.standard.double(forKey: "patience")
        return s > 0 ? s : 30
    }()
    #else
    static let total: TimeInterval = 30
    #endif

    /// The wait after a try, counted from 0.
    static func wait(after attempt: Int) -> TimeInterval {
        min(0.5 * pow(2, Double(min(attempt, 8))), 8)
    }

    /// How many times a song's address may be replaced with nothing coming
    /// from the new one, before the song stops there.
    static let addresses = 4

    /// The wait before a song's nth new address: none before the first,
    /// which most often is all it takes.
    static func wait(beforeAddress n: Int) -> TimeInterval {
        n <= 1 ? 0 : total / 30 * 4 * pow(2, Double(n - 2))
    }
}

extension Error {
    /// Trouble with the network or with YouTube's servers, which passes,
    /// rather than with the song: worth asking again for.
    var isPassing: Bool {
        if isCancellation { return false }
        if isNetworkFailure || self is URLError { return true }
        if let e = self as? MusicError {
            switch e {
            case .tryAgain: return true
            // 401 and 403 refuse the visitor, and the next one may do; so
            // does a 400 for a failed precondition. 200 with anything but
            // an answer is some gateway's.
            case .http(let code, let message):
                return [200, 401, 403, 408, 410, 429].contains(code) || code >= 500
                    || code == 400 && message?.contains("Precondition") == true
            default: return false
            }
        }
        return (self as NSError).underlyingErrors.contains(where: \.isPassing)
    }

    /// What went wrong, for the log: no address asked for, since a
    /// stream's carries the listener's own.
    var logged: String {
        if self is MusicError { return "\(self)" }
        let e = self as NSError
        let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { " under \($0.domain) \($0.code)" } ?? ""
        return "\(e.domain) \(e.code)\(under)"
    }
}
