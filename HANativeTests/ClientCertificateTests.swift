import Foundation
import Testing
@testable import HANative

/// mTLS: reading the .p12, answering challenges, the error message. Nothing here writes the Keychain.
@Suite struct ClientCertificateTests {
    /// Self-signed client certificate, CN "homatic-test", password "test", valid until 2126.
    static let p12 = Data(base64Encoded: """
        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
        eAICCAA=
        """, options: .ignoreUnknownCharacters)!

    @Test func inspectReadsNameAndExpiry() throws {
        let info = try ClientCertificate.inspect(Self.p12, password: "test")
        #expect(info.name == "homatic-test")
        #expect((info.expires ?? .distantPast) > Date(timeIntervalSince1970: 4_000_000_000))
    }

    @Test func wrongPassword() {
        #expect(throws: ClientCertificate.ImportError.wrongPassword) { try ClientCertificate.inspect(Self.p12, password: "nope") }
        #expect(throws: ClientCertificate.ImportError.wrongPassword) { try ClientCertificate.install(Self.p12, password: "nope") }
    }

    @Test func notAPKCS12File() {
        #expect(throws: (any Error).self) { try ClientCertificate.inspect(Data("hello".utf8), password: "") }
    }

    @Test func onlyClientCertificateChallengesAreAnswered() {
        for method in [NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodHTTPBasic] {
            let (disposition, credential) = HATLSDelegate.answer(Self.challenge(method))
            #expect(disposition == .performDefaultHandling)
            #expect(credential == nil)
        }
    }

    @Test func askedWithoutCertificateExplainsTheFailure() throws {
        try #require(!ClientCertificate.isSet)
        let (disposition, _) = HATLSDelegate.answer(Self.challenge(NSURLAuthenticationMethodClientCertificate))
        #expect(disposition == .performDefaultHandling)
        // TLS 1.3: the refusal arrives as a dropped connection, nothing certificate-specific in the error.
        #expect(ClientCertificate.explain(URLError(.networkConnectionLost)) != nil)
    }

    @Test func rejectedCertificate() {
        #expect(ClientCertificate.explain(URLError(.clientCertificateRejected)) != nil)
    }

    @Test func plainAssetWithoutCertificate() throws {
        try #require(!ClientCertificate.isSet)
        let (asset, loader) = CertificateAssetLoader.asset(URL(string: "https://ha.example/api/hls/x/master_playlist.m3u8")!)
        #expect(loader == nil)
        #expect(asset.resourceLoader.delegate == nil)
    }

    private static func challenge(_ method: String) -> URLAuthenticationChallenge {
        let space = URLProtectionSpace(host: "ha.example", port: 443, protocol: "https", realm: nil, authenticationMethod: method)
        return URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
                                          failureResponse: nil, error: nil, sender: NoSender())
    }

    private final class NoSender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }
}
