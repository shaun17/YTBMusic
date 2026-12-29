import Foundation
import Network
import Observation
import Synchronization

/// Whether the app may use the network, by three signs: the system's path
/// out, a probe once a request fails for want of the network (a plane's
/// Wi-Fi, unpaid for, looks connected and lets nothing through), and the
/// listener's own switch. Offline, only what is cached plays, and nothing
/// is asked of the network.
@MainActor
@Observable
final class AppNetwork {
    static let shared = AppNetwork()

    /// The system has a path out.
    private(set) var systemOnline = true
    /// Requests fail though the system has a path: probed again every
    /// quarter minute till one comes through.
    private(set) var unreachable = false
    /// Offline by choice: not even probed.
    var manualOffline: Bool = UserDefaults.standard.bool(forKey: AppNetwork.manualKey) {
        didSet {
            guard manualOffline != oldValue else { return }
            UserDefaults.standard.set(manualOffline, forKey: Self.manualKey)
            let was = oldValue || !systemOnline || unreachable
            if !manualOffline, systemOnline {
                // Whatever was found before goes: asked afresh.
                unreachable = false
                retrying?.cancel()
                retrying = nil
                Task { _ = await verify() }
            }
            changed(wasOffline: was)
        }
    }
    /// Said once, when requests turn out to go nowhere.
    var notice: String?

    var isOffline: Bool { manualOffline || !systemOnline || unreachable }

    @ObservationIgnored private var offlineSince: Date?
    /// Offline for so short a while that it may be nothing: the system says
    /// so for a moment as the app wakes, or moves from Wi-Fi to cellular.
    var justWentOffline: Bool {
        !manualOffline && isOffline && offlineSince.map { Date.now.timeIntervalSince($0) < 10 } ?? false
    }

    /// Whether the network, just gone, is back in a few seconds; `anyway`,
    /// however long ago it went, unless by choice.
    func comesBack(within seconds: Double = 3, anyway: Bool = false) async -> Bool {
        guard justWentOffline || (anyway && !manualOffline) else { return !isOffline }
        for _ in 0..<Int(seconds * 5) where isOffline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return !isOffline
    }

    /// The same, from any thread: the downloads' queues, the image loader.
    nonisolated static var isOfflineNow: Bool { mirror.withLock { $0 } }

    private nonisolated static let manualKey = "manualOffline"
    private nonisolated static let mirror = Mutex(UserDefaults.standard.bool(forKey: manualKey))
    private nonisolated static let probeURL = URL(string: "https://www.youtube.com/generate_204")!
    private nonisolated static let probeSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    private let monitor = NWPathMonitor()
    @ObservationIgnored private var probing: Task<Bool, Never>?
    @ObservationIgnored private var retrying: Task<Void, Never>?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in self?.pathChanged(ok) }
        }
        monitor.start(queue: DispatchQueue(label: "network-path"))
    }

    // MARK: Reports

    /// A request failed: when for want of the network, the network is
    /// probed, and found gone, taken for offline.
    nonisolated static func report(_ error: Error) {
        guard error.isNetworkFailure else { return }
        Task { @MainActor in shared.suspect() }
    }

    /// A request came back as no API answers: probed, to tell a captive
    /// Wi-Fi from a change on YouTube's side.
    nonisolated static func check() {
        Task { @MainActor in shared.suspect() }
    }

    private func suspect() {
        guard !manualOffline, systemOnline, !unreachable else { return }
        Task { _ = await verify() }
    }

    /// Probes now, and says whether the network goes anywhere: at most a
    /// few seconds, a dozen when it goes nowhere.
    func verify() async -> Bool {
        if manualOffline || !systemOnline { return false }
        if let probing { return await probing.value }
        // Known before anyone waiting for it goes on, by whichever call.
        let task = Task {
            let ok = await Self.confirm { await Self.probe() }
            probing = nil
            reached(ok)
            return ok
        }
        probing = task
        return await task.value
    }

    /// Back in the foreground, or wherever the network may have come back:
    /// found unreachable before, probed now rather than at the next turn.
    func recheck() {
        guard unreachable else { return }
        Task { _ = await verify() }
    }

    /// Whether the network goes anywhere, by a probe, and when it finds
    /// nothing, by another a moment later: one request lost (to a
    /// connection gone stale in the background, a second without signal)
    /// does not take a working network for gone.
    nonisolated static func confirm(_ probe: @Sendable () async -> Bool, after pause: Duration = .seconds(1)) async -> Bool {
        if await probe() { return true }
        try? await Task.sleep(for: pause)
        return await probe()
    }

    nonisolated static func probe() async -> Bool {
        #if DEBUG
        if DebugFaults.failsProbe() { return false }
        #endif
        var req = URLRequest(url: probeURL)
        req.httpMethod = "HEAD"
        guard let (_, resp) = try? await probeSession.data(for: req), let http = resp as? HTTPURLResponse else { return false }
        // A captive Wi-Fi answers for any host, from its own.
        return http.statusCode == 204 && http.url?.host == probeURL.host
    }

    // MARK: State

    private func pathChanged(_ ok: Bool) {
        let was = isOffline
        let cameBack = ok && !systemOnline
        systemOnline = ok
        // A new way out, or back from none: taken as working, and probed.
        if ok, cameBack || unreachable { Task { _ = await verify() } }
        changed(wasOffline: was)
    }

    #if DEBUG
    /// As if the system said there is a path out, or none.
    func debugPath(_ ok: Bool) { pathChanged(ok) }
    #endif

    private func reached(_ ok: Bool) {
        guard !manualOffline, systemOnline else { return }
        let was = isOffline
        unreachable = !ok
        if ok {
            retrying?.cancel()
            retrying = nil
        } else if retrying == nil {
            retrying = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    guard let self, !Task.isCancelled, self.unreachable else { return }
                    _ = await self.verify()
                }
            }
        }
        if !was, isOffline { notice = "网络不可用，只播放已缓存的歌" }
        changed(wasOffline: was)
    }

    private func changed(wasOffline: Bool) {
        let now = isOffline
        Self.mirror.withLock { $0 = now }
        if !now { notice = nil }
        if now != wasOffline {
            offlineSince = now ? .now : nil
            NotificationCenter.default.post(name: .networkStatusChanged, object: nil)
        }
    }
}

extension Notification.Name {
    /// The app went offline, or back online: `AppNetwork.shared.isOffline` says which.
    static let networkStatusChanged = Notification.Name("networkStatusChanged")
}

extension URL {
    /// The site a host is of, its last two labels: youtube.com for
    /// music.youtube.com, googlevideo.com for any of its stream hosts.
    var site: String? { host?.split(separator: ".").suffix(2).joined(separator: ".") }
}

extension Error {
    /// The request never reached YouTube: no network, a network that goes
    /// nowhere, or a captive Wi-Fi's page in place of the answer.
    var isNetworkFailure: Bool {
        if let e = self as? MusicError {
            switch e {
            case .offline, .captive: return true
            default: return false
            }
        }
        guard let code = (self as? URLError)?.code else { return false }
        return networkFailureCodes.contains(code)
    }
}

private let networkFailureCodes: Set<URLError.Code> = [
    .notConnectedToInternet, .timedOut, .cannotFindHost, .cannotConnectToHost,
    .networkConnectionLost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
    // A captive Wi-Fi taking over a secure connection.
    .secureConnectionFailed, .serverCertificateUntrusted,
]
