import Foundation
import os
import Security

/// mTLS: an optional client certificate (a PKCS#12 identity, `.p12` / `.pfx`) for a server behind a proxy that asks for one.
/// Stored in the shared Keychain group (app + widgets + notifications), never leaves the device; presented only when a
/// server asks for it, and only by the sessions that talk to the HA server (`HATLSDelegate`) – plugin registries, radar
/// tiles, feedback etc. never see it.
enum ClientCertificate {
    struct Info: Equatable {
        /// The certificate's subject (usually its common name).
        let name: String
        let expires: Date?
    }

    enum ImportError: LocalizedError, Equatable {
        case wrongPassword
        case unreadable
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .wrongPassword: return String(localized: "Wrong certificate password")
            case .unreadable: return String(localized: "The file has no certificate with a private key (.p12 / .pfx)")
            case .keychain(let s): return String(localized: "The certificate couldn't be saved (\(Int(s)))")
            }
        }
    }

    /// The imported certificate, if any.
    static var info: Info? { loaded().info }
    static var isSet: Bool { loaded().credential != nil }

    /// What `HATLSDelegate` answers a client-certificate challenge with.
    static func credential() -> URLCredential? { loaded().credential }

    /// What the file holds (checks the password), without saving it.
    static func inspect(_ p12: Data, password: String) throws -> Info {
        Entry(try parse(p12, password: password)).info!
    }

    /// Checks the file and password, then replaces the saved certificate.
    @discardableResult
    static func install(_ p12: Data, password: String) throws -> Info {
        let identity = try parse(p12, password: password)
        let stored = try JSONEncoder().encode(Stored(p12: p12, password: password))
        SecItemDelete(baseQuery as CFDictionary)
        var q = baseQuery
        q[kSecValueData as String] = stored
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw ImportError.keychain(status) }
        let entry = Entry(identity)
        cache.withLock { $0 = entry }
        return entry.info!
    }

    /// `unlessReplaced`: an `info` read earlier – a certificate imported since (signed in again meanwhile) is kept.
    static func remove(unlessReplaced earlier: Info? = nil) {
        if let earlier, info != earlier { return }
        SecItemDelete(baseQuery as CFDictionary)
        cache.withLock { $0 = Entry(nil) }
    }

    /// A failure right after a server asked for a certificate we don't have: the message says so. The error itself
    /// can't tell – TLS 1.3 servers drop the connection after the handshake ("connection lost"), proxies answer 400 / 403.
    static func explain(_ error: Error) -> String? {
        if let e = error as? URLError, e.code == .clientCertificateRejected {
            return String(localized: "The server rejected the client certificate")
        }
        guard !isSet, let asked = askedWithout.withLock({ $0 }), Date().timeIntervalSince(asked) < 30 else { return nil }
        return String(localized: "The server asks for a client certificate (mTLS) – import it under Client certificate.")
    }

    /// A server asked for a certificate and none was set (`HATLSDelegate`).
    static func noteAskedWithout() { askedWithout.withLock { $0 = Date() } }
    private static let askedWithout = OSAllocatedUnfairLock<Date?>(initialState: nil)

    // MARK: - Storage

    private struct Stored: Codable {
        let p12: Data
        let password: String
    }

    private struct Entry {
        let credential: URLCredential?
        let info: Info?

        init(_ identity: SecIdentity?) {
            guard let identity else { credential = nil; info = nil; return }
            credential = URLCredential(identity: identity, certificates: nil, persistence: .forSession)
            var cert: SecCertificate?
            SecIdentityCopyCertificate(identity, &cert)
            info = Info(name: cert.flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "?",
                        expires: cert.flatMap { SecCertificateCopyNotValidAfterDate($0) as Date? })
        }
    }

    /// Read from the Keychain once per process (every request's challenge asks), refreshed by `install` / `remove`.
    private static let cache = OSAllocatedUnfairLock<Entry?>(initialState: nil)

    private static func loaded() -> Entry {
        if let e = cache.withLock({ $0 }) { return e }
        let e = Entry(debugIdentity() ?? read())
        cache.withLock { $0 = e }
        return e
    }

    private static func read() -> SecIdentity? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return try? parse(stored.p12, password: stored.password)
    }

    /// Debug builds can be given a certificate via launch environment (`HA_CLIENT_CERT`: a .p12 path,
    /// `HA_CLIENT_CERT_PASSWORD`), like `HA_URL` / `HA_TOKEN`; never saved.
    private static func debugIdentity() -> SecIdentity? {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let path = env["HA_CLIENT_CERT"], let data = FileManager.default.contents(atPath: path) {
            return try? parse(data, password: env["HA_CLIENT_CERT_PASSWORD"] ?? "")
        }
        #endif
        return nil
    }

    /// In memory only: iOS doesn't add the imported identity to the Keychain.
    private static func parse(_ p12: Data, password: String) throws -> SecIdentity {
        var items: CFArray?
        let status = SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items)
        if status == errSecAuthFailed || status == errSecPkcs12VerifyFailure { throw ImportError.wrongPassword }
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let any = first[kSecImportItemIdentity as String] else { throw ImportError.unreadable }
        return any as! SecIdentity
    }

    private static var baseQuery: [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "com.istvanmakary.homatic",
                                kSecAttrAccount as String: "client_certificate"]
        if let group = AppGroup.keychainGroup { q[kSecAttrAccessGroup as String] = group }
        return q
    }
}

/// Delegate of every session that talks to the HA server: answers a client-certificate request (mTLS) with the imported
/// certificate, everything else (server trust, redirects) the default way. Delegates with more to do call `answer`.
final class HATLSDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = HATLSDelegate()

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) { Self.answer(challenge) }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) { Self.answer(challenge) }

    static func answer(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate else {
            return (.performDefaultHandling, nil)
        }
        guard let credential = ClientCertificate.credential() else {
            ClientCertificate.noteAskedWithout()
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, credential)
    }
}

extension URLSession {
    /// A session for the HA server (presents the client certificate when asked).
    static func ha(_ configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
        URLSession(configuration: configuration, delegate: HATLSDelegate.shared, delegateQueue: nil)
    }

    /// `URLSession.shared` for the HA server: the socket, pictures, avatars.
    static let haShared = URLSession(configuration: .default, delegate: HATLSDelegate.shared, delegateQueue: nil)
}
