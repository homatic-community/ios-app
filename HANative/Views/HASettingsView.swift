import SwiftUI
import WebKit

/// Profile → Home Assistant settings: HA's own `/config` pages in a web view, signed in with the app's session
/// (frontend external auth, `?external_auth=1`). The page asks for a token through the `getExternalAuth` handler and gets
/// only the short-lived access token; the refresh token stays in the app. On the external bus the app answers `config/get`
/// with `hasSidebar: true`: no hamburger / web sidebar, the native back button leaves. Only this page load. Admins only.
struct HASettingsView: View {
    /// Catalog: the loading state without a page (the mock server has no frontend).
    var preview = false
    @Environment(HAStore.self) private var store
    @State private var loading = true
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if !preview, let base = store.connection.baseURL {
                HAFrontendView(base: base, connection: store.connection, loading: $loading, error: $error)
                    .id(attempt)
                    .opacity(loading || error != nil ? 0 : 1)
            }
            if let error {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { self.error = nil; loading = true; attempt += 1 }
                }
            } else if loading {
                LoadingView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AppBackground())
        .navigationTitle("Home Assistant settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// HA's frontend in a web view, signed in with the app's session; `path` is the page it opens (`/config`, a dashboard view…).
struct HAFrontendView: UIViewRepresentable {
    let base: URL
    var path = "/config"
    let connection: HAConnection
    @Binding var loading: Bool
    @Binding var error: String?

    /// One in-memory store per app run: the frontend's files stay cached between openings, nothing is written to disk.
    @MainActor private static let dataStore = WKWebsiteDataStore.nonPersistent()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = Self.dataStore
        for name in Coordinator.handlers { cfg.userContentController.add(context.coordinator, name: name) }
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.isOpaque = false
        v.backgroundColor = .clear
        v.allowsBackForwardNavigationGestures = true
        v.navigationDelegate = context.coordinator
        v.uiDelegate = context.coordinator
        context.coordinator.base = base
        v.load(URLRequest(url: Self.url(base, path: path)))
        return v
    }

    func updateUIView(_ v: WKWebView, context: Context) {
        context.coordinator.parent = self
        // Local ↔ remote switch: continue on the new address, same page.
        guard !Coordinator.sameOrigin(base, context.coordinator.base) else { return }
        context.coordinator.base = base
        let current = v.url?.path() ?? ""
        v.load(URLRequest(url: Self.url(base, path: current.isEmpty ? path : current)))
    }

    static func dismantleUIView(_ v: WKWebView, coordinator: Coordinator) {
        for name in Coordinator.handlers { v.configuration.userContentController.removeScriptMessageHandler(forName: name) }
    }

    static func url(_ base: URL, path: String) -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.path = path
        c.queryItems = [URLQueryItem(name: "external_auth", value: "1")]
        return c.url!
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        static let handlers = ["getExternalAuth", "revokeExternalAuth", "externalBus"]
        var parent: HAFrontendView
        var base: URL

        init(_ parent: HAFrontendView) {
            self.parent = parent
            base = parent.base
        }

        static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
            a.scheme == b.scheme && a.host() == b.host() && a.port == b.port
        }

        /// 0 / nil = the scheme's default port.
        private static func port(_ p: Int, _ scheme: String) -> Int {
            p != 0 ? p : scheme == "https" ? 443 : 80
        }

        // MARK: External auth, external bus

        func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
            // Answers only to the HA page itself, never to an iframe or another site.
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, origin.protocol == base.scheme, origin.host == base.host(),
                  Self.port(origin.port, origin.protocol) == Self.port(base.port ?? 0, base.scheme ?? ""),
                  let body = message.body as? [String: Any], let web = message.webView else { return }
            if message.name == "externalBus" { externalBus(body, web); return }
            guard let callback = body["callback"] as? String, callback.wholeMatch(of: /[A-Za-z_$][A-Za-z0-9_$]*/) != nil
            else { return }
            switch message.name {
            case "getExternalAuth":
                let force = body["force"] as? Bool ?? false
                Task {
                    do {
                        let (token, expiresIn) = try await parent.connection.frontendAccessToken(force: force)
                        let data = try JSONSerialization.data(withJSONObject: ["access_token": token, "expires_in": expiresIn])
                        _ = try? await web.evaluateJavaScript("\(callback)(true, \(String(decoding: data, as: UTF8.self)))")
                    } catch {
                        _ = try? await web.evaluateJavaScript("\(callback)(false)")
                    }
                }
            default:
                // Log out on the web page: the app's session is signed out in the app (Profile → Sign out), not here.
                Task { _ = try? await web.evaluateJavaScript("\(callback)(false)") }
            }
        }

        /// Only `config/get` is answered (`hasSidebar`: the frontend hides its menu button and never opens its drawer);
        /// the rest (`frontend/loaded`, `sidebar/show`, `theme-update`, …) needs nothing from the app.
        private func externalBus(_ msg: [String: Any], _ web: WKWebView) {
            guard msg["type"] as? String == "config/get", let id = msg["id"] as? Int,
                  let data = try? JSONSerialization.data(withJSONObject: [
                      "id": id, "type": "result", "success": true, "result": ["hasSidebar": true],
                  ] as [String: Any]) else { return }
            Task { _ = try? await web.evaluateJavaScript("window.externalBus(\(String(decoding: data, as: UTF8.self)))") }
        }

        // MARK: Navigation

        /// HA's own pages stay here; links to other sites (docs, integrations' pages) open in Safari.
        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if Self.sameOrigin(url, base) || ["about", "blob", "data"].contains(url.scheme ?? "") { return .allow }
            if action.targetFrame?.isMainFrame == false { return .allow }
            openExternally(url)
            return .cancel
        }

        /// `target=_blank`: never a second web view.
        func webView(_ web: WKWebView, createWebViewWith cfg: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if Self.sameOrigin(url, base) { web.load(action.request) } else { openExternally(url) }
            }
            return nil
        }

        private func openExternally(_ url: URL) {
            guard ["http", "https", "mailto", "tel"].contains(url.scheme ?? "") else { return }
            UIApplication.shared.open(url)
        }

        func webView(_ web: WKWebView, didFinish nav: WKNavigation!) {
            parent.loading = false
        }

        /// mTLS: the client certificate goes to HA's own host only.
        func webView(_ web: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard challenge.protectionSpace.host == base.host() else { return (.performDefaultHandling, nil) }
            return HATLSDelegate.answer(challenge)
        }

        func webView(_ web: WKWebView, didFail nav: WKNavigation!, withError error: Error) { failed(error) }

        func webView(_ web: WKWebView, didFailProvisionalNavigation nav: WKNavigation!, withError error: Error) {
            failed(error)
        }

        private func failed(_ error: Error) {
            let e = error as NSError
            // A superseded load, or our own cancel (a link handed to Safari: WebKit's "frame load interrupted", 102).
            if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
            parent.loading = false
            parent.error = error.localizedDescription
        }
    }
}
