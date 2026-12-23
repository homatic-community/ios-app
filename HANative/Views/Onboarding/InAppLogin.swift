import AuthenticationServices
import UIKit
import WebKit

/// mTLS sign-in: the browser sheet (`ASWebAuthenticationSession`) can't present the app's client certificate, so with one
/// set, HA's login page opens in an in-app web view instead – non-persistent website data, no script of ours on the
/// page, the certificate only for the login host. It catches the `homatic://auth` redirect like the browser sheet does.
@MainActor
final class InAppLogin: NSObject, WKNavigationDelegate, UIAdaptivePresentationControllerDelegate {
    private let host: String?
    private var continuation: CheckedContinuation<URL, Error>?
    private weak var sheet: UIViewController?

    private init(host: String?) { self.host = host }

    /// The callback URL, like `WebAuthenticationSession.authenticate`; closing the sheet throws `.canceledLogin`.
    static func authenticate(_ url: URL) async throws -> URL {
        let login = InAppLogin(host: url.host())
        return try await withCheckedThrowingContinuation { c in
            login.continuation = c
            login.present(url)
        }
    }

    private func present(_ url: URL) {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = self
        let page = UIViewController()
        page.view = web
        page.title = host
        page.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.finish(.failure(ASWebAuthenticationSessionError(.canceledLogin)))
        })
        let nav = UINavigationController(rootViewController: page)
        nav.presentationController?.delegate = self
        sheet = nav
        guard let top = Self.topViewController() else {
            finish(.failure(ASWebAuthenticationSessionError(.presentationContextInvalid)))
            return
        }
        // The sheet keeps this object (its delegate) alive until it finishes.
        objc_setAssociatedObject(nav, &Self.key, self, .OBJC_ASSOCIATION_RETAIN)
        top.present(nav, animated: true)
        web.load(URLRequest(url: url))
    }

    private static var key = 0

    private func finish(_ result: Result<URL, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        sheet?.dismiss(animated: true)
        c.resume(with: result)
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var vc = scene?.keyWindow?.rootViewController
        while let next = vc?.presentedViewController, !next.isBeingDismissed { vc = next }
        return vc
    }

    // MARK: Delegates

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finish(.failure(ASWebAuthenticationSessionError(.canceledLogin)))
    }

    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.absoluteString.hasPrefix(Credentials.redirect) {
            finish(.success(url))
            return .cancel
        }
        return .allow
    }

    func webView(_ web: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.host == host else { return (.performDefaultHandling, nil) }
        return HATLSDelegate.answer(challenge)
    }

    func webView(_ web: WKWebView, didFailProvisionalNavigation nav: WKNavigation!, withError error: Error) {
        let e = error as NSError
        // Superseded, or our own cancel of the `homatic://` redirect (WebKit's "frame load interrupted", 102).
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        finish(.failure(error))
    }
}
