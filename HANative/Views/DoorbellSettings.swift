import SwiftUI

/// Profile → Doorbell: any video intercom in Home Assistant rings here like a call – the camera live, talking where the
/// camera can, and the door's opener. The doorbells are set up in the Homatic integration in Home Assistant; here only
/// what belongs to this device: reacting at all, ringing with the app closed, a test ring.
struct DoorbellSettingsView: View {
    struct Preset {
        var enabled = true
        var admin = true
        /// nil: the Homatic integration isn't installed.
        var remote: DoorbellRemote?
        /// Its device list (admins).
        var homaticDevices: [HomaticDevice] = []
    }

    /// nil: the live settings; fixed for stories.
    var preset: Preset?
    @Environment(HAStore.self) private var store
    @Environment(\.openURL) private var openURL
    @AppStorage(DoorbellConfig.enabledKey) private var enabled = true
    @AppStorage(KioskSettings.enabledKey) private var kioskEnabled = false
    @State private var integration = DoorbellIntegration.shared
    @State private var homaticDevices: [HomaticDevice] = []
    @State private var busy: String?
    @State private var error: String?

    static let integrationURL = URL(string: "https://github.com/homatic-community/ha-integration")!

    private var server: String { store.credentials.auth.id }
    private var isAdmin: Bool { preset?.admin ?? store.isAdmin }
    private var remote: DoorbellRemote? { preset == nil ? integration.remote(server: server) : preset?.remote }
    /// HA answered (or it's a story): without a remote the integration is missing, not just not asked yet.
    private var known: Bool { preset != nil || remote != nil || integration.asked.contains(server) }

    var body: some View {
        Form {
            Section {
                Toggle("Doorbell on this device", isOn: preset == nil ? $enabled : .constant(preset!.enabled))
            } footer: {
                Text("When it rings, a call screen comes up with the camera, the door opener and – where the camera can – talking.")
            }
            if let remote {
                doorbellSection(remote)
                ringSection(remote)
            } else if known {
                missingSection
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Doorbell")
        .navigationBarTitleDisplayMode(.inline)
        .task { if let preset { homaticDevices = preset.homaticDevices } }
        .task(id: store.epoch) {
            guard preset == nil, store.epoch > 0 else { return }
            await integration.refresh(store)
            await loadHomaticDevices()
        }
    }

    // MARK: - Doorbells

    @ViewBuilder private func doorbellSection(_ r: DoorbellRemote) -> some View {
        Section {
            if r.doorbells.isEmpty {
                Text("No doorbell is set up in the Homatic integration yet.").foregroundStyle(.secondary)
            }
            ForEach(r.doorbells, id: \.signal) { c in
                Button { DoorbellCenter.shared.ring(c, id: "test-\(UUID().uuidString)") } label: {
                    LabeledContent {
                        Text("Test ring")
                    } label: {
                        Label(c.name, systemImage: "bell.and.waves.left.and.right")
                    }
                }
            }
            if isAdmin {
                Button { openURL(haIntegrationURL ?? Self.integrationURL) } label: {
                    Label("Set up in Home Assistant", systemImage: "arrow.up.forward.app")
                }
            }
        } footer: {
            Text("Set up in Home Assistant (Homatic integration), the same on every device. Test ring rings only here; the door isn't opened unless you tap Open door.")
        }
    }

    private var haIntegrationURL: URL? { store.connection.baseURL?.appending(path: "config/integrations/integration/homatic") }

    /// Without the integration there's nothing to ring: where to get it.
    private var missingSection: some View {
        Section {
            Button { openURL(Self.integrationURL) } label: {
                Label("Homatic integration", systemImage: "arrow.up.forward.app")
            }
        } header: {
            Text("Needs the Homatic integration")
        } footer: {
            Text(isAdmin
                 ? "Doorbells are set up in Home Assistant, once for every device. Add the Homatic integration (custom repository homatic-community/ha-integration), then add your doorbell there."
                 : "Doorbells are set up in Home Assistant, once for every device. Ask an admin to add the Homatic integration.")
        }
    }

    // MARK: - Ringing with the app closed

    /// HA rings the devices on its list: admins see and change every Homatic device, others their own.
    @ViewBuilder private func ringSection(_ r: DoorbellRemote) -> some View {
        if isAdmin {
            Section {
                if homaticDevices.isEmpty {
                    Text("No Homatic devices with notifications in Home Assistant yet.").foregroundStyle(.secondary)
                }
                ForEach(homaticDevices, id: \.id) { d in
                    Toggle(isOn: Binding(get: { d.ring }, set: { on in Task { await setRing(d.id, on) } })) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name)
                                if let note = note(d, own: d.id == r.device?.id) {
                                    Text(note).font(.caption).foregroundStyle(d.problems.isEmpty ? Color.secondary : Color.orange)
                                }
                            }
                            if busy == d.id { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(busy != nil)
                }
            } header: {
                Text("Ring when the app is closed")
            } footer: {
                Text("Like a phone call: rings and shows the caller even when the phone is locked. Home Assistant rings every device turned on here.")
            }
        } else if !kioskEnabled {
            Section {
                Toggle(isOn: Binding(get: { r.device?.ring == true }, set: { on in
                    guard let id = r.device?.id else { return }
                    Task { await setRing(id, on) }
                })) {
                    HStack {
                        Text("Ring when the app is closed")
                        if busy != nil { Spacer(); ProgressView() }
                    }
                }
                .disabled(r.device == nil || busy != nil)
            } footer: {
                Text(r.device == nil
                     ? "Turn notifications on first (Profile → Notifications): Home Assistant reaches this device through them."
                     : "Like a phone call: rings and shows the caller even when the phone is locked.")
            }
        }
    }

    /// The caption under a device: this device, and what keeps it from ringing with the app closed.
    private func note(_ d: HomaticDevice, own: Bool) -> String? {
        var parts: [String] = []
        if own { parts.append(String(localized: "This device")) } else if let u = d.user { parts.append(u) }
        for p in d.problems {
            switch p {
            case "no_push": parts.append(String(localized: "no push token"))
            case "no_voip": parts.append(String(localized: "no VoIP token"))
            case "old_app": parts.append(String(localized: "old app version"))
            default: break
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func loadHomaticDevices() async {
        guard preset == nil, isAdmin, remote != nil else { return }
        if let list = try? await integration.devices(store: store) {
            let own = remote?.device?.id
            homaticDevices = list.sorted { ($0.id == own ? 0 : 1, $0.name) < ($1.id == own ? 0 : 1, $1.name) }
        }
    }

    private func setRing(_ id: String, _ on: Bool) async {
        func apply() {
            if let i = homaticDevices.firstIndex(where: { $0.id == id }) { homaticDevices[i].ring = on }
        }
        guard preset == nil else { apply(); return }
        busy = id; defer { busy = nil }
        error = nil
        do {
            try await integration.setRing(id, on, store: store)
            apply()
            Telemetry.signal("Doorbell.ringsClosed", ["on": String(on), "own": String(id == remote?.device?.id)])
        } catch {
            self.error = error.localizedDescription
        }
    }
}
