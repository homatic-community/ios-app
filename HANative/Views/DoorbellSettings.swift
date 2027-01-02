import SwiftUI

/// Profile → Doorbell: any video intercom in Home Assistant rings here like a call – the camera live, talking where the
/// camera can, and the door's opener. The doorbells – and which devices ring with the app closed – are set up in the
/// Homatic integration in Home Assistant; here only whether this device reacts at all, and a test ring.
struct DoorbellSettingsView: View {
    struct Preset {
        var enabled = true
        var admin = true
        /// nil: the Homatic integration isn't installed.
        var remote: DoorbellRemote?
    }

    /// nil: the live settings; fixed for stories.
    var preset: Preset?
    @Environment(HAStore.self) private var store
    @Environment(\.openURL) private var openURL
    @AppStorage(DoorbellConfig.enabledKey) private var enabled = true
    @State private var integration = DoorbellIntegration.shared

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
            } else if known {
                missingSection
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Doorbell")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.epoch) {
            guard preset == nil, store.epoch > 0 else { return }
            await integration.refresh(store)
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
            Text("Set up in Home Assistant (Homatic integration), the same on every device – also which devices ring with the app closed. Test ring rings only here; the door isn't opened unless you tap Open door.")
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
}
