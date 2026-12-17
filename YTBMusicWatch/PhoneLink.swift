import Foundation
import WatchConnectivity

/// The watch's side: it asks, the phone answers and plays. A message
/// wakes the phone's app if it isn't running.
final class PhoneLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = PhoneLink()

    override private init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}

    func ask(_ request: WatchRequest) async throws -> WatchReply {
        let session = WCSession.default
        // Activation takes a moment at launch: the first requests wait for it.
        for _ in 0..<30 where session.activationState != .activated {
            try await Task.sleep(for: .milliseconds(100))
        }
        let data = try JSONEncoder().encode(request)
        let answer: Data
        do {
            answer = try await withCheckedThrowingContinuation { done in
                session.sendMessageData(data, replyHandler: { done.resume(returning: $0) },
                                        errorHandler: { done.resume(throwing: $0) })
            }
        } catch let error as WCError {
            throw PhoneError(error)
        }
        let reply = try JSONDecoder().decode(WatchReply.self, from: answer)
        if let said = reply.error { throw PhoneError.said(said) }
        return reply
    }
}

enum PhoneError: LocalizedError {
    case unreachable
    case noAnswer
    case said(String)
    case other(String)

    init(_ error: WCError) {
        switch error.code {
        case .notReachable, .deviceNotPaired, .watchAppNotInstalled, .companionAppNotInstalled: self = .unreachable
        case .messageReplyTimedOut, .messageReplyFailed: self = .noAnswer
        default: self = .other(error.localizedDescription)
        }
    }

    var errorDescription: String? {
        switch self {
        case .unreachable: "连不上 iPhone"
        case .noAnswer: "iPhone 没有回应"
        case .said(let s), .other(let s): s
        }
    }
}
