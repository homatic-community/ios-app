import AuthenticationServices
import SwiftUI

/// Local + remote address (or the local one over a VPN), then sign-in on HA's own page (OAuth, two-step code) – no password field in the app.
/// A long-lived token still works, folded away. Once signed in, a card shows the store loading.
struct OnboardingServerStep: View {
    enum Status: Equatable {
        case loading
        case ready(entities: Int, dashboards: Int)
        case failed(String)
    }

    let nav: OnboardingNav
    /// nil until signed in.
    let status: Status?
    let onSignedIn: (Credentials) -> Void
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var local = "http://homeassistant.local:8123"
    @State private var remote = ""
    @State private var vpn = false
    @State private var token = ""
    @State private var showToken = false
    @State private var showCertificate = ClientCertificate.isSet
    /// Catalog: shown instead of the Keychain's client certificate.
    private let certificatePreset: ClientCertificate.Info?
    @State private var signingIn = false
    @State private var testing = false
    @State private var demoSigningIn = false
    @State private var error: String?

    /// `vpn` / `local`: catalog presets.
    init(nav: OnboardingNav, status: Status?, error: String? = nil, vpn: Bool = false, local: String? = nil,
         certificate: ClientCertificate.Info? = nil, onSignedIn: @escaping (Credentials) -> Void) {
        self.nav = nav
        self.status = status
        self.onSignedIn = onSignedIn
        certificatePreset = certificate
        if certificate != nil { _showCertificate = State(initialValue: true) }
        _error = State(initialValue: error)
        _vpn = State(initialValue: vpn)
        if let local { _local = State(initialValue: local) }
    }

    var body: some View {
        OnboardingPage(nav: nav, primary: status == nil ? "Sign in" : "Continue", primaryBusy: signingIn,
                       primaryDisabled: testing || demoSigningIn,
                       action: { if status == nil { Task { await signIn() } } else { nav.next() } }) {
            IconTile(symbol: "server.rack", size: 52, ring: true)
            OnboardingTitle(title: "Connect your server",
                            subtitle: "You sign in on your Home Assistant's own page; your password never reaches the app.")
            if let status {
                statusCard(status)
            } else {
                form
            }
        }
    }

    @ViewBuilder private var form: some View {
        VStack(spacing: 0) {
            field("house", "Local address", vpn ? "Through your VPN, on any network" : "On your home network",
                  URLField(placeholder: vpn ? "http://192.168.1.10:8123" : "http://homeassistant.local:8123", text: $local))
            if vpn, let warning = ServerAddress.vpnWarning(local: local) {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(Typo.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            }
            Divider().padding(.vertical, 12)
            Toggle(isOn: $vpn.animation()) {
                HStack(spacing: 12) {
                    IconTile(symbol: "lock.shield", size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Connect over VPN").font(Typo.cardTitle)
                        Text("WireGuard, Tailscale… – no remote address needed").font(Typo.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !vpn {
                Divider().padding(.vertical, 12)
                field("globe", "Remote address (optional)", "Nabu Casa or your own domain, away from home",
                      URLField(placeholder: "https://….ui.nabu.casa", text: $remote))
            }
        }
        .onboardingCard()
        if let error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(Typo.caption)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        demoButton
        DisclosureGroup("Use a token instead", isExpanded: $showToken) {
            VStack(alignment: .leading, spacing: 10) {
                SecureField("Long-lived access token", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(12)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text("HA → Profile → Security → Long-lived access tokens. The token is stored in the Keychain, only on this device.")
                    .font(Typo.caption).foregroundStyle(.secondary)
                Button { Task { await test() } } label: {
                    if testing { ProgressView() } else { Text("Connect") }
                }
                .buttonStyle(.bordered)
                .disabled(token.isEmpty || testing || signingIn || demoSigningIn)
            }
            .padding(.top, 10)
        }
        .font(Typo.header)
        .tint(.secondary)
        DisclosureGroup("Client certificate (mTLS)", isExpanded: $showCertificate) {
            VStack(alignment: .leading, spacing: 10) {
                ClientCertificateRow(preset: certificatePreset)
                    .font(Typo.rowName)
                    .tint(.accentColor)
                Text("Only if your server or its reverse proxy asks for one (.p12 / .pfx). Sent only to your Home Assistant; then the sign-in page opens in the app.")
                    .font(Typo.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
        }
        .font(Typo.header)
        .tint(.secondary)
    }

    /// No Home Assistant (yet), or App Review: the shared demo home, signed in with its published account.
    private var demoButton: some View {
        Button { Task { await tryDemo() } } label: {
            HStack(spacing: 12) {
                IconTile(symbol: "sparkles", size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Try the demo home").font(Typo.cardTitle).foregroundStyle(.primary)
                    Text("No Home Assistant? Explore a shared demo home.").font(Typo.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if demoSigningIn { ProgressView() } else { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onboardingCard()
        .disabled(signingIn || testing || demoSigningIn)
    }

    private func field(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey,
                       _ input: URLField) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: symbol, size: 36)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Typo.cardTitle)
                    Text(detail).font(Typo.caption).foregroundStyle(.secondary)
                }
                input
                    .font(.system(.body, design: .rounded))
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    @ViewBuilder private func statusCard(_ status: Status) -> some View {
        HStack(spacing: 14) {
            switch status {
            case .loading:
                ProgressView().frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Signed in").font(Typo.cardTitle)
                    Text("Loading your home…").font(Typo.caption).foregroundStyle(.secondary)
                }
            case .ready(let entities, let dashboards):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(.green)
                    .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connected").font(Typo.cardTitle)
                    Text("\(entities) entities · \(dashboards) dashboards").font(Typo.caption).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Image(systemName: "wifi.exclamationmark").font(.system(size: 24)).foregroundStyle(.orange)
                    .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Signed in").font(Typo.cardTitle)
                    Text(message).font(Typo.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .onboardingCard()
        .accessibilityElement(children: .combine)
    }

    private func signIn() async {
        error = nil
        signingIn = true; defer { signingIn = false }
        do {
            let c = try ServerAddress.validate(local: local, remote: remote, auth: .longLived(""), vpn: vpn)
            Telemetry.signal("Onboarding.signIn", ["method": "login", "result": "started", "local": String(c.localURL != nil),
                                                   "remote": String(c.remoteURL != nil), "vpn": String(vpn)])
            if let signedIn = try await LoginFlow.run(c, webAuth: webAuth) {
                Telemetry.signal("Onboarding.signIn", ["method": "login", "result": "ok"])
                onSignedIn(signedIn)
            } else {
                Telemetry.signal("Onboarding.signIn", ["method": "login", "result": "cancelled"])
            }
        } catch {
            self.error = ClientCertificate.explain(error) ?? error.localizedDescription
            Telemetry.signal("Onboarding.signIn", ["method": "login", "result": "failed", "kind": Self.failureKind(error)])
        }
    }

    /// Address validation errors by kind; the rest via `Telemetry.kind`.
    private static func failureKind(_ error: Error) -> String {
        error is ServerAddress.Invalid ? "invalidAddress" : Telemetry.kind(error)
    }

    /// The demo server as the (remote) address, signed in with the demo account; if that fails, its login page
    /// (prefilled with the same account) in the browser sheet.
    private func tryDemo() async {
        error = nil
        demoSigningIn = true; defer { demoSigningIn = false }
        local = ""
        vpn = false
        remote = DemoServer.url.absoluteString
        var c = Credentials(localURL: nil, remoteURL: DemoServer.url, auth: .longLived(""))
        Telemetry.signal("Onboarding.signIn", ["method": "demo", "result": "started"])
        do {
            c.auth = try await HAAuth.demoLogin()
            c.save()
            Telemetry.signal("Onboarding.signIn", ["method": "demo", "result": "ok"])
            onSignedIn(c)
        } catch {
            Telemetry.signal("Onboarding.signIn", ["method": "demo", "result": "browserFallback", "kind": Telemetry.kind(error)])
            do {
                if let signedIn = try await LoginFlow.run(c, webAuth: webAuth) {
                    Telemetry.signal("Onboarding.signIn", ["method": "demo", "result": "ok"])
                    onSignedIn(signedIn)
                } else {
                    Telemetry.signal("Onboarding.signIn", ["method": "demo", "result": "cancelled"])
                }
            } catch {
                self.error = ClientCertificate.explain(error) ?? error.localizedDescription
                Telemetry.signal("Onboarding.signIn", ["method": "demo", "result": "failed", "kind": Telemetry.kind(error)])
            }
        }
    }

    /// With a remote address the token is only checked over https.
    private func test() async {
        error = nil
        testing = true; defer { testing = false }
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let c: Credentials
        do { c = try ServerAddress.validate(local: local, remote: remote, auth: .longLived(tok), vpn: vpn) }
        catch {
            self.error = ClientCertificate.explain(error) ?? error.localizedDescription
            Telemetry.signal("Onboarding.signIn", ["method": "token", "result": "failed", "kind": "invalidAddress"])
            return
        }
        Telemetry.signal("Onboarding.signIn", ["method": "token", "result": "started", "local": String(c.localURL != nil),
                                               "remote": String(c.remoteURL != nil), "vpn": String(vpn)])
        do {
            try await Self.probe(c.remoteURL ?? c.localURL!, token: tok, timeout: c.remoteURL == nil ? 5 : 10)
        } catch {
            self.error = ClientCertificate.explain(error) ?? error.localizedDescription
            Telemetry.signal("Onboarding.signIn", ["method": "token", "result": "failed", "kind": Telemetry.kind(error)])
            return
        }
        c.save()
        Telemetry.signal("Onboarding.signIn", ["method": "token", "result": "ok"])
        onSignedIn(c)
    }

    /// GET /api/ with the token: 200 if it is valid.
    private static func probe(_ base: URL, token: String, timeout: TimeInterval) async throws {
        var req = URLRequest(url: base.appendingPathComponent("api/"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = timeout
        let session = URLSession.ha()
        defer { session.finishTasksAndInvalidate() }
        let (_, resp) = try await session.data(for: req, delegate: SameOriginRedirects.shared)
        guard let http = resp as? HTTPURLResponse else { throw HAError.notConnected }
        guard http.statusCode == 200 else { throw HAError.authFailed("HTTP \(http.statusCode)") }
    }
}
