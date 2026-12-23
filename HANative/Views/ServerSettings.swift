import SwiftUI

/// Local + remote (Nabu Casa) address and the home Wi-Fi networks the local address belongs to – or, over a VPN, the local address only.
struct ServerSettingsView: View {
    @Environment(HAStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Catalog: shown instead of the store's credentials.
    var preset: Credentials?
    /// Catalog: shown instead of the Keychain's client certificate.
    var certificatePreset: ClientCertificate.Info?
    @State private var local = ""
    @State private var remote = ""
    @State private var vpn = false
    @State private var error: String?
    @State private var loaded = false
    @State private var ssids: [String] = []
    @State private var addingSSID = false

    var body: some View {
        Form {
            Section("Connection") {
                LabeledContent("Status", value: store.connection.statusText)
                if !store.entityIDs.isEmpty {
                    LabeledContent("Entities", value: "\(store.entityIDs.count)")
                }
            }
            Section {
                Toggle("Connect over VPN", isOn: $vpn)
            } footer: {
                Text("The local address is used everywhere, through your own VPN (WireGuard, Tailscale…). No remote address needed.")
            }
            Section {
                URLField(placeholder: vpn ? "http://192.168.1.10:8123" : "http://homeassistant.local:8123", text: $local)
            } header: { Text("Local address") } footer: {
                if vpn, let warning = ServerAddress.vpnWarning(local: local) {
                    Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if vpn {
                    Text("Always used, on any network.")
                } else {
                    Text("Used on the home Wi-Fi. If no home Wi-Fi is set, it is tried first on any Wi-Fi, but the token is only sent here if the address answers as Home Assistant.")
                }
            }
            if !vpn { remoteAndWiFi }
            Section {
                ClientCertificateRow(preset: certificatePreset) { store.connection.restart() }
            } header: { Text("Client certificate (mTLS)") } footer: {
                Text("Only if your server or its reverse proxy asks for one. Sent only to your Home Assistant, only when it asks; kept in the Keychain on this device.")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if !store.connection.log.isEmpty {
                Section("Connection log") {
                    ForEach(store.connection.log.reversed()) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(e.date, format: .dateTime.hour().minute().second())
                                .foregroundStyle(.secondary)
                            Text(e.text)
                        }
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let c = preset ?? store.credentials
            local = c.localURL?.absoluteString ?? ""
            remote = c.remoteURL?.absoluteString ?? ""
            vpn = c.viaVPN
            ssids = c.homeSSIDs
        }
    }

    @ViewBuilder private var remoteAndWiFi: some View {
        Section {
            URLField(placeholder: "https://….ui.nabu.casa", text: $remote)
        } header: { Text("Remote address (Nabu Casa)") } footer: {
            Text("Away from home, and when the local address doesn't respond.")
        }
        Section {
            ForEach(ssids, id: \.self) { Label($0, systemImage: "wifi") }
                .onDelete { ssids.remove(atOffsets: $0) }
            Button { Task { await addCurrent() } } label: {
                HStack {
                    Label("Add current Wi-Fi", systemImage: "plus.circle")
                    if addingSSID { Spacer(); ProgressView() }
                }
            }
            .disabled(addingSSID)
        } header: { Text("Home Wi-Fi") } footer: {
            Text("On other Wi-Fi networks and on cellular the remote address is used. iOS only reveals the Wi-Fi name with location access.")
        }
    }

    private func addCurrent() async {
        error = nil
        addingSSID = true; defer { addingSSID = false }
        guard await LocationAccess.shared.request() else {
            error = String(localized: "Location access is needed for the Wi-Fi name: Settings → Home → Location → While Using the App.")
            return
        }
        guard let s = await WiFi.currentSSID() else {
            error = String(localized: "Couldn't read the Wi-Fi name. Are you on Wi-Fi?")
            return
        }
        if !ssids.contains(s) { ssids.append(s) }
        Telemetry.signal("Settings.addCurrentWiFi")
    }

    private func save() {
        error = nil
        let c: Credentials
        do { c = try ServerAddress.validate(local: local, remote: remote, auth: store.credentials.auth, ssids: ssids, vpn: vpn) }
        catch { self.error = error.localizedDescription; return }
        if c != store.credentials {
            Telemetry.signal("Settings.server", ["local": String(c.localURL != nil), "remote": String(c.remoteURL != nil),
                                                 "homeWiFi": Telemetry.bucket(c.homeSSIDs.count), "vpn": String(c.viaVPN)])
            store.connection.update(c)
        }
        dismiss()
    }
}

struct URLField: View {
    let placeholder: String
    @Binding var text: String
    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
    }
}

enum ServerAddress {
    struct Invalid: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Over a VPN only the local address counts (required); the remote address and home Wi-Fi are dropped.
    static func validate(local: String, remote: String, auth: Credentials.Auth, ssids: [String] = [],
                         vpn: Bool = false) throws -> Credentials {
        let l = local.trimmingCharacters(in: .whitespaces), r = remote.trimmingCharacters(in: .whitespaces)
        let lu = Credentials.normalize(l, defaultScheme: "http")
        if vpn {
            guard let lu else { throw Invalid(message: String(localized: "Over VPN the local address is required")) }
            return Credentials(localURL: lu, viaVPN: true, auth: auth)
        }
        let ru = Credentials.normalize(r, defaultScheme: "https")
        if !l.isEmpty, lu == nil { throw Invalid(message: String(localized: "Invalid local address")) }
        if !r.isEmpty, ru == nil { throw Invalid(message: String(localized: "Invalid remote address")) }
        if let ru, ru.scheme != "https" { throw Invalid(message: String(localized: "The remote address must use https")) }
        if lu == nil, ru == nil { throw Invalid(message: String(localized: "At least one address is required")) }
        return Credentials(localURL: lu, remoteURL: ru, homeSSIDs: ssids, auth: auth)
    }

    /// `.local` names are resolved by multicast DNS, which doesn't cross a VPN: the IP address is needed there.
    static func vpnWarning(local: String) -> String? {
        guard let host = Credentials.normalize(local, defaultScheme: "http")?.host()?.lowercased(),
              host.hasSuffix(".local") else { return nil }
        return String(localized: "Over VPN, .local names usually don't resolve – use the server's IP address (e.g. http://192.168.1.10:8123).")
    }
}
