import SwiftUI

/// Profile → Doorbell: any video intercom in Home Assistant rings here like a call – the camera live, talking where the
/// camera can, and the door's opener. With the Homatic integration in HA the setup comes from there (read-only here);
/// without it it's guessed from the entities, every part can be changed, and it's stored on this device.
struct DoorbellSettingsView: View {
    struct Preset {
        var config: DoorbellConfig?
        var enabled = true
        var admin = true
        /// Homatic devices in HA, this device first; `ringing`: the ones the automation calls.
        var devices: [RingDevice] = []
        var ringing: Set<String> = []
        /// Set up in the Homatic integration (HA) instead of on this device; `homaticDevices`: its device list (admins).
        var remote: DoorbellRemote?
        var homaticDevices: [HomaticDevice] = []
    }

    /// nil: the live settings; fixed for stories.
    var preset: Preset?
    @Environment(HAStore.self) private var store
    @AppStorage(DoorbellConfig.enabledKey) private var enabled = true
    @AppStorage(KioskSettings.enabledKey) private var kioskEnabled = false
    @AppStorage("doorbell_config_version") private var version = 0
    @State private var config: DoorbellConfig?
    @State private var devices: [RingDevice] = []
    @State private var ringing: Set<String> = []
    @State private var busyService: String?
    @State private var error: String?
    @State private var integration = DoorbellIntegration.shared
    @State private var homaticDevices: [HomaticDevice] = []
    @Environment(\.openURL) private var openURL

    private var server: String { store.credentials.auth.id }
    private var isAdmin: Bool { preset?.admin ?? store.isAdmin }
    private var push: PushManager { .shared }
    private var remote: DoorbellRemote? { preset == nil ? integration.remote(server: server) : preset?.remote }

    var body: some View {
        Form {
            Section {
                Toggle("Doorbell on this device", isOn: preset == nil ? $enabled : .constant(preset!.enabled))
            } footer: {
                Text("When it rings, a call screen comes up with the camera, the door opener and – where the camera can – talking.")
            }
            if let remote {
                integrationSections(remote)
            } else if let c = config {
                setup(c)
                closedSection(c)
                Section {
                    Button {
                        if let d = DoorbellConfig.detect(store) { save(c.redetected(d)) }
                    } label: {
                        Label("Detect again", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button { DoorbellCenter.shared.ring(c, id: "test-\(UUID().uuidString)") } label: {
                        Label("Test ring", systemImage: "bell.and.waves.left.and.right")
                    }
                } footer: {
                    Text("Detect again keeps the camera and the go2rtc stream. Test ring rings only here; the door isn't opened unless you tap Open door.")
                }
            } else {
                Section {
                    Text("No doorbell found. Pick its ring signal:").foregroundStyle(.secondary)
                    signalPicker(nil)
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Doorbell")
        .navigationBarTitleDisplayMode(.inline)
        .task { load() }
        .task(id: store.epoch) {
            guard preset == nil, store.epoch > 0 else { return }
            await integration.refresh(store)
            await loadHomaticDevices()
        }
    }

    private func load() {
        if let preset {
            config = preset.config
            devices = preset.devices
            ringing = preset.ringing
            homaticDevices = preset.homaticDevices
            return
        }
        guard remote == nil else { return }
        config = DoorbellConfig.load(server: server) ?? DoorbellConfig.detect(store)
        if let c = config, DoorbellConfig.load(server: server) == nil { save(c) }
        Task { await loadRinging() }
    }

    private func save(_ c: DoorbellConfig?) {
        config = c
        guard preset == nil else { return }
        DoorbellConfig.save(c, server: server)
        version += 1
    }

    private func binding<T>(_ key: WritableKeyPath<DoorbellConfig, T>) -> Binding<T>? {
        guard let c = config else { return nil }
        return Binding(get: { c[keyPath: key] }, set: { v in var n = c; n[keyPath: key] = v; save(n) })
    }

    // MARK: - Setup

    @ViewBuilder private func setup(_ c: DoorbellConfig) -> some View {
        Section("Ring") {
            field("Name", text: binding(\.name)!)
            signalPicker(c)
            if case .state = c.signalKind {
                field("Ringing state", text: Binding(get: { c.ringValue ?? "ringing" }, set: { v in var n = c; n.ringValue = v; save(n) }))
            }
            entityPicker("Camera", domains: ["camera"], value: binding(\.camera)!)
            entityPicker("Opens the door", domains: ["switch", "lock", "button", "input_button", "script"], value: binding(\.unlock)!)
        }
        Section {
            entityPicker("Answer button", domains: ["button", "input_button"], value: binding(\.answer)!)
            entityPicker("Hang-up button", domains: ["button", "input_button"], value: binding(\.hangup)!)
            Toggle("Hang up right after answering", isOn: Binding(get: { c.hangUpOnAnswer == true },
                                                                   set: { v in var n = c; n.hangUpOnAnswer = v; save(n) }))
            field("go2rtc stream", text: Binding(get: { c.go2rtcStream ?? "" },
                                                 set: { v in var n = c; n.go2rtcStream = v.isEmpty ? nil : v; save(n) }),
                  prompt: "none")
        } header: { Text("Intercom") } footer: {
            Text("Answer / hang-up: the intercom's own buttons, pressed when you answer and hang up. \"Hang up right after answering\" frees the door station for talking once the indoor station went quiet (Hikvision). Talking goes through Home Assistant where the camera supports two-way audio; for others (e.g. Hikvision) name a go2rtc stream – for every user through the WebRTC Camera integration, without it admins only.")
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: LocalizedStringKey? = nil) -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: prompt.map { Text($0) })
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .foregroundStyle(.secondary)
        }
    }

    private func signalPicker(_ c: DoorbellConfig?) -> some View {
        let ids = store.entityIDs.filter { id in
            id.hasPrefix("event.") || id.hasPrefix("binary_sensor.") || (id.hasPrefix("sensor.") && id.contains("call"))
        }
        return entityLink("Ring signal", ids: ids, value: Binding(get: { c?.signal }, set: { id in
            guard let id else { return }
            var n = c ?? DoorbellConfig(name: store.entity(id).name, signal: id)
            n.signal = id
            save(n)
        }), allowsNone: false)
    }

    private func entityPicker(_ title: LocalizedStringKey, domains: Set<String>, value: Binding<String?>) -> some View {
        entityLink(title, ids: store.entityIDs.filter { domains.contains(DoorbellConfig.domain($0)) }, value: value)
    }

    /// A row opening a searchable entity list.
    private func entityLink(_ title: LocalizedStringKey, ids: [String], value: Binding<String?>, allowsNone: Bool = true) -> some View {
        NavigationLink {
            EntityChoiceList(title: title, ids: ids, selection: value, allowsNone: allowsNone)
        } label: {
            LabeledContent(title) {
                Text(value.wrappedValue.map { store.entity($0).name } ?? String(localized: "None"))
            }
        }
    }

    // MARK: - Set up in Home Assistant (Homatic integration)

    @ViewBuilder private func integrationSections(_ r: DoorbellRemote) -> some View {
        if r.doorbells.isEmpty {
            Section {
                Text("No doorbell is set up in the Homatic integration yet.").foregroundStyle(.secondary)
            }
        }
        ForEach(r.doorbells, id: \.signal) { c in
            Section {
                summaryRow("Ring signal", c.signal)
                summaryRow("Camera", c.camera)
                summaryRow("Opens the door", c.unlock)
                if c.answer != nil { summaryRow("Answer button", c.answer) }
                if c.hangup != nil { summaryRow("Hang-up button", c.hangup) }
                LabeledContent("Talking") {
                    Text(c.go2rtcStream.map { "go2rtc: \($0)" } ?? String(localized: "Home Assistant"))
                }
                Button { DoorbellCenter.shared.ring(c, id: "test-\(UUID().uuidString)") } label: {
                    Label("Test ring", systemImage: "bell.and.waves.left.and.right")
                }
            } header: {
                Text(c.name)
            } footer: {
                if c.signal == r.doorbells.last?.signal {
                    Text("Set up in Home Assistant (Homatic integration), the same on every device. Test ring rings only here; the door isn't opened unless you tap Open door.")
                }
            }
        }
        if isAdmin {
            Section {
                Button {
                    if let u = store.connection.baseURL?.appending(path: "config/integrations/integration/homatic") { openURL(u) }
                } label: {
                    Label("Set up in Home Assistant", systemImage: "arrow.up.forward.app")
                }
            }
        }
        integrationRingSection(r)
    }

    private func summaryRow(_ title: LocalizedStringKey, _ id: String?) -> some View {
        LabeledContent(title) {
            Text(id.map { store.entity($0).name } ?? String(localized: "None"))
        }
    }

    /// HA rings the devices on its list: admins see and change every Homatic device, others their own.
    @ViewBuilder private func integrationRingSection(_ r: DoorbellRemote) -> some View {
        if isAdmin {
            Section {
                if homaticDevices.isEmpty {
                    Text("No Homatic devices with notifications in Home Assistant yet.").foregroundStyle(.secondary)
                }
                ForEach(homaticDevices, id: \.id) { d in
                    Toggle(isOn: Binding(get: { d.ring }, set: { on in Task { await setHomaticRing(d.id, on) } })) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name)
                                if let note = note(d, own: d.id == r.device?.id) {
                                    Text(note).font(.caption).foregroundStyle(d.problems.isEmpty ? Color.secondary : Color.orange)
                                }
                            }
                            if busyService == d.id { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(busyService != nil)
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
                    Task { await setHomaticRing(id, on) }
                })) {
                    HStack {
                        Text("Ring when the app is closed")
                        if busyService != nil { Spacer(); ProgressView() }
                    }
                }
                .disabled(r.device == nil || busyService != nil)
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

    private func setHomaticRing(_ id: String, _ on: Bool) async {
        func apply() {
            if let i = homaticDevices.firstIndex(where: { $0.id == id }) { homaticDevices[i].ring = on }
        }
        guard preset == nil else { apply(); return }
        busyService = id; defer { busyService = nil }
        error = nil
        do {
            try await integration.setRing(id, on, store: store)
            apply()
            Telemetry.signal("Doorbell.ringsClosed", ["on": String(on), "own": String(id == remote?.device?.id), "source": "integration"])
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - Ringing with the app closed

    /// One Homatic device registered in HA (its `mobile_app` entry) and the `notify` service that reaches it.
    struct RingDevice: Hashable {
        let name: String
        let service: String
    }

    @ViewBuilder private func closedSection(_ c: DoorbellConfig) -> some View {
        if isAdmin {
            // Admins choose for every Homatic device – family members' phones included (they can't write automations).
            Section {
                if devices.isEmpty {
                    Text("No Homatic devices with notifications in Home Assistant yet.").foregroundStyle(.secondary)
                }
                ForEach(devices, id: \.self) { d in
                    Toggle(isOn: Binding(get: { ringing.contains(d.service) }, set: { on in Task { await setRinging(d.service, on, c) } })) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name)
                                if d.service == ownService { Text("This device").font(.caption).foregroundStyle(.secondary) }
                            }
                            if busyService == d.service { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(busyService != nil)
                }
            } header: {
                Text("Ring when the app is closed")
            } footer: {
                Text("Like a phone call: rings and shows the caller even when the phone is locked. The app keeps an automation in Home Assistant (\"Homatic – …\") that calls every device turned on here.")
            }
        } else if !kioskEnabled {
            Section {
                Toggle("Ring when the app is closed", isOn: .constant(false)).disabled(true)
            } footer: {
                Text("Needs an admin user in Home Assistant. An admin can turn it on for this device in their own app: Profile → Doorbell.")
            }
        }
    }

    private var ownService: String? { preset == nil ? push.registration?.service : preset?.devices.first?.service }

    /// The Homatic devices in HA (admins only: `config_entries/get`) and which of them the automation calls.
    private func loadRinging() async {
        guard preset == nil, isAdmin, remote == nil, let c = config else { return }
        if let entries = try? await store.connection.command(["type": "config_entries/get", "domain": "mobile_app"]).array {
            devices = entries.compactMap { $0["title"]?.string }
                .filter { $0.hasSuffix(" Homatic") }
                .map { RingDevice(name: $0.replacingOccurrences(of: " Homatic", with: ""), service: PushRegistration.service(deviceName: $0)) }
                .sorted { ($0.service == ownService ? 0 : 1, $0.name) < ($1.service == ownService ? 0 : 1, $1.name) }
        }
        if let a = try? await DoorbellAutomation.load(c) { ringing = Set(DoorbellAutomation.services(in: a)) }
    }

    private func setRinging(_ service: String, _ on: Bool, _ c: DoorbellConfig) async {
        guard preset == nil else {
            if on { ringing.insert(service) } else { ringing.remove(service) }
            return
        }
        busyService = service; defer { busyService = nil }
        error = nil
        do {
            try await DoorbellAutomation.set(service, ringing: on, config: c)
            if on { ringing.insert(service) } else { ringing.remove(service) }
            Telemetry.signal("Doorbell.ringsClosed", ["on": String(on), "own": String(service == ownService)])
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Picks one entity: searchable by name and id, the id under each name (several "Answer call"s look alike).
struct EntityChoiceList: View {
    let title: LocalizedStringKey
    let ids: [String]
    @Binding var selection: String?
    var allowsNone = true
    @Environment(HAStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = q.isEmpty ? ids : ids.filter { $0.lowercased().contains(q) || store.entity($0).name.lowercased().contains(q) }
        List {
            if allowsNone, q.isEmpty { row(nil) }
            ForEach(shown, id: \.self) { row($0) }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text("Search entities"))
    }

    private func row(_ id: String?) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(id.map { store.entity($0).name } ?? String(localized: "None")).foregroundStyle(.primary)
                    if let id { Text(id).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if selection == id { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
