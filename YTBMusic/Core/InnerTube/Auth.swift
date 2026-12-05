import CryptoKit
import Foundation
import Security

/// Signed in, requests carry the cookies of a YouTube account, as a browser
/// signed in to music.youtube.com sends them, and the SAPISIDHASH its web
/// player signs each request with: a hash of the time, the SAPISID cookie
/// and the origin. The cookies come from a sign-in to Google in a web view
/// and are kept in the keychain.
final class Auth: @unchecked Sendable {
    static let shared = Auth()

    /// Where a sign-in starts: it ends on YouTube, signed in.
    static let loginURL = URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&continue="
        + "https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F")!

    private let lock = NSLock()
    private var header: String?
    private var sapisid = "", sapisid1p = "", sapisid3p = ""

    private init() {
        if let saved = Keychain.read(), Self.parse(saved) != nil {
            apply(saved)
        }
    }

    var isSignedIn: Bool {
        lock.withLock { header != nil }
    }

    /// Makes requests carry cookies, a Cookie header ("SID=…; SAPISID=…"),
    /// and reports whether they are an account's.
    @discardableResult
    func setCookies(_ header: String) -> Bool {
        guard Self.parse(header) != nil else { return false }
        apply(header)
        Keychain.save(header)
        return true
    }

    /// Takes the new values YouTube gives the account's cookies as it
    /// rotates them, so the sign-in lasts as a browser's does.
    func merge(_ cookies: [HTTPCookie]) {
        let updated: String? = lock.withLock {
            guard let header else { return nil }
            var names: [String] = []
            var jar: [String: String] = [:]
            for part in header.split(separator: ";") {
                let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { continue }
                if jar[String(kv[0])] == nil { names.append(String(kv[0])) }
                jar[String(kv[0])] = String(kv[1])
            }
            var changed = false
            for c in cookies where c.domain.hasSuffix("youtube.com") && jar[c.name] != nil && jar[c.name] != c.value {
                if c.value.isEmpty { continue }
                jar[c.name] = c.value
                changed = true
            }
            guard changed else { return nil }
            let fresh = names.map { "\($0)=\(jar[$0]!)" }.joined(separator: "; ")
            self.header = fresh
            return fresh
        }
        if let updated { Keychain.save(updated) }
    }

    func signOut() {
        lock.withLock {
            header = nil
            sapisid = ""
            sapisid1p = ""
            sapisid3p = ""
        }
        Keychain.delete()
    }

    /// Adds the account's cookies and signature to a request from origin.
    func sign(_ request: inout URLRequest, origin: String) {
        let (header, p, p1, p3) = lock.withLock { (self.header, sapisid, sapisid1p, sapisid3p) }
        guard let header else { return }
        let ts = String(Int(Date().timeIntervalSince1970))
        func hash(_ cookie: String) -> String {
            let digest = Insecure.SHA1.hash(data: Data("\(ts) \(cookie) \(origin)".utf8))
            return ts + "_" + digest.map { String(format: "%02x", $0) }.joined()
        }
        var authz = "SAPISIDHASH " + hash(p)
        if !p1.isEmpty { authz += " SAPISID1PHASH " + hash(p1) }
        if !p3.isEmpty { authz += " SAPISID3PHASH " + hash(p3) }
        request.setValue(header, forHTTPHeaderField: "Cookie")
        request.setValue(authz, forHTTPHeaderField: "Authorization")
        request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        request.setValue(origin, forHTTPHeaderField: "X-Origin")
    }

    private func apply(_ header: String) {
        guard let jar = Self.parse(header) else { return }
        lock.withLock {
            self.header = header
            sapisid = jar["SAPISID"] ?? jar["__Secure-3PAPISID"] ?? ""
            sapisid1p = jar["__Secure-1PAPISID"] ?? ""
            sapisid3p = jar["__Secure-3PAPISID"] ?? ""
        }
    }

    /// The cookies of a header, if it has those of an account.
    private static func parse(_ header: String) -> [String: String]? {
        var jar: [String: String] = [:]
        for part in header.split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, !kv[0].isEmpty { jar[String(kv[0])] = String(kv[1]) }
        }
        return jar["SAPISID"] != nil || jar["__Secure-3PAPISID"] != nil ? jar : nil
    }
}

/// The account's cookies, kept on this device only.
private enum Keychain {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "wenren.YTBMusic.auth",
            kSecAttrAccount as String: "youtube-cookies",
        ]
    }

    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String) {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
