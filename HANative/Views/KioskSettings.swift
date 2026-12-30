import LocalAuthentication
import SwiftUI

/// Profile → Kiosk mode: a wall tablet showing one dashboard. Stored only on this device.
struct KioskSettingsView: View {
    struct Preset {
        var enabled = true
        /// A passcode is set on the device.
        var authAvailable = true
        var biometry: LABiometryType = .faceID
    }

    /// nil: the live settings; fixed for stories.
    var preset: Preset?
    @Environment(HAStore.self) private var store
    @Environment(KioskController.self) private var kiosk
    @AppStorage(KioskSettings.enabledKey) private var enabled = false
    @AppStorage(KioskSettings.dashboardKey) private var dashboard = ""
    @AppStorage(KioskSettings.idleReturnKey) private var idleReturn = KioskSettings.defaultIdleReturn
    @AppStorage(KioskSettings.dimAfterKey) private var dimAfter = KioskSettings.defaultDimAfter
    @AppStorage(KioskSettings.dimBrightnessKey) private var dimBrightness = KioskSettings.defaultDimBrightness
    @AppStorage(KioskSettings.wakeBrightnessKey) private var wakeBrightness = KioskSettings.defaultWakeBrightness
    @AppStorage(KioskSettings.clockKey) private var clock = true
    @AppStorage(KioskSettings.statusLineKey) private var statusLine = true
    @AppStorage(KioskSettings.entitiesKey) private var entities = ""
    @AppStorage(KioskSettings.hideStatusBarKey) private var hideStatusBar = true
    @AppStorage(KioskSettings.keepAwakeKey) private var keepAwake = KioskSettings.KeepAwake.always.rawValue
    @AppStorage(KioskSettings.requireAuthKey) private var requireAuth = true
    @AppStorage(DashboardOrder.key) private var dashboardOrder = ""

    private var isOn: Bool { preset?.enabled ?? enabled }
    private var authAvailable: Bool { preset?.authAvailable ?? kiosk.authAvailable }

    var body: some View {
        Form {
            Section {
                Toggle("Kiosk mode", isOn: Binding(get: { isOn }, set: { on in Task { await setEnabled(on) } }))
                if !authAvailable {
                    Label("Set a passcode on this device first (Settings → Face ID & Passcode), otherwise anyone can leave kiosk mode.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text("Shows one dashboard without the tab bar, keeps the screen on, goes back to the start and dims when nobody touches it. Tap with two fingers to bring the tab bar back.")
            }
            Section {
                Picker("Start dashboard", selection: $dashboard) {
                    Text("First tab").tag("")
                    ForEach(DashboardOrder.apply(store.dashboards, raw: dashboardOrder)) { d in
                        Text(d.title).tag(d.id)
                    }
                }
                Picker("Back to start", selection: $idleReturn) {
                    ForEach(KioskSettings.idleReturnChoices, id: \.self) { Text(Self.minutes($0)).tag($0) }
                }
            } footer: {
                Text("After this long without a touch, open pop-ups close and the start dashboard comes back.")
            }
            Section {
                Button { startScreensaver() } label: {
                    Label("Start screen saver", systemImage: "moon.fill")
                }
                Picker("Dim after", selection: $dimAfter) {
                    ForEach(KioskSettings.dimChoices, id: \.self) { Text(Self.minutes($0)).tag($0) }
                }
                LabeledContent("Brightness") {
                    HStack(spacing: 10) {
                        Slider(value: $dimBrightness, in: 0...0.3, step: 0.01)
                        Text(Self.percent(dimBrightness)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 40, alignment: .trailing)
                    }
                    .frame(maxWidth: 220)
                }
                Picker("Brightness when it wakes", selection: $wakeBrightness) {
                    ForEach(KioskSettings.wakeBrightnessChoices, id: \.self) { v in
                        Text(v < 0 ? String(localized: "As before") : Self.percent(v)).tag(v)
                    }
                }
                Toggle("Show the clock", isOn: $clock)
                Toggle("Dashboard status line", isOn: $statusLine)
                NavigationLink { KioskEntitiesView() } label: {
                    LabeledContent("Entities") {
                        let n = KioskSettings.entities(entities).count
                        Text(n == 0 ? String(localized: "None") : "\(n)")
                    }
                }
            } header: {
                Text("Screen saver")
            } footer: {
                Text("The status line is the start dashboard's header text (a markdown card at the top of its first view), with its templates live.")
            }
            Section {
                Picker("Keep the screen on", selection: $keepAwake) {
                    ForEach(KioskSettings.KeepAwake.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Hide the status bar", isOn: $hideStatusBar)
            }
            Section {
                Toggle(unlockTitle, isOn: Binding(get: { preset.map(\.authAvailable) ?? (requireAuth && authAvailable) },
                                                  set: { on in Task { await setRequireAuth(on) } }))
                    .disabled(!authAvailable)
            } footer: {
                Text("The tab bar and these settings come back only after the device unlock. With Face ID, anyone whose face is set up on this device can unlock it.")
            }
            Section {
                Text("To stop the home gesture from leaving the app too, turn on Guided Access (Settings → Accessibility → Guided Access) and triple-click the side button in Homatic. The app can't enforce that by itself.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if kiosk.chromeVisible {
                Section {
                    Button { kiosk.hideChrome() } label: {
                        Label("Back to kiosk mode", systemImage: "rectangle.inset.filled")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Kiosk mode")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: idleReturn) { _, m in Telemetry.signal("Settings.kiosk", ["idleReturn": String(m)]) }
        .onChange(of: dimAfter) { _, m in Telemetry.signal("Settings.kiosk", ["dimAfter": String(m)]) }
        .onChange(of: keepAwake) { _, k in Telemetry.signal("Settings.kiosk", ["keepAwake": k]) }
    }

    private var unlockTitle: LocalizedStringKey {
        switch preset?.biometry ?? kiosk.biometry {
        case .faceID: return "Unlock with Face ID or passcode"
        case .touchID: return "Unlock with Touch ID or passcode"
        default: return "Unlock with the passcode"
        }
    }

    static func percent(_ v: Double) -> String { (v).formatted(.percent.precision(.fractionLength(0))) }

    static func minutes(_ m: Int) -> String {
        m == 0 ? String(localized: "Off") : String(localized: "\(m) min")
    }

    /// Right now, also as a preview with kiosk mode off; a tap wakes it.
    private func startScreensaver() {
        guard preset == nil else { return }
        Telemetry.signal("Kiosk.screensaverStarted", ["kiosk": String(enabled)])
        kiosk.dim(preview: true)
    }

    private func setEnabled(_ on: Bool) async {
        guard preset == nil, on != enabled else { return }
        if !on, !(await kiosk.confirm()) { return }
        enabled = on
        Telemetry.signal("Settings.kiosk", ["on": String(on), "auth": String(requireAuth && authAvailable)])
    }

    private func setRequireAuth(_ on: Bool) async {
        guard preset == nil, on != requireAuth else { return }
        if !on, enabled, !(await kiosk.confirm()) { return }
        requireAuth = on
        Telemetry.signal("Settings.kiosk", ["auth": String(on)])
    }
}

/// Profile → Kiosk mode → Entities: what the screen saver shows under the clock, in order. Without a search it
/// offers the start dashboard's own entities; hidden and diagnostic ones are left out everywhere.
struct KioskEntitiesView: View {
    /// Fixed choice (stories); nil: the saved one.
    var preset: [String]?
    @Environment(HAStore.self) private var store
    @AppStorage(KioskSettings.entitiesKey) private var raw = ""
    @AppStorage(KioskSettings.dashboardKey) private var dashboardID = ""
    @AppStorage(DashboardOrder.key) private var dashboardOrder = ""
    @State private var query = ""
    /// The start dashboard's entities, once its config has loaded.
    @State private var onDashboard: [String]?
    @State private var deviceNames: [String: String] = [:]

    private var startDashboard: DashboardInfo? {
        let ordered = DashboardOrder.apply(store.dashboards, raw: dashboardOrder)
        return KioskSettings.dashboard(saved: dashboardID, tabs: DashboardOrder.tabs(ordered), all: ordered)
    }

    var body: some View {
        let chosen = preset ?? KioskSettings.entities(raw)
        let candidates = store.entityIDs.filter { !store.isSecondary($0) }
        List {
            Section {
                if chosen.isEmpty {
                    Text("None yet – add some below.").foregroundStyle(.secondary)
                }
                ForEach(chosen, id: \.self) { id in row(id) }
                    .onMove { from, to in
                        var ids = chosen
                        ids.move(fromOffsets: from, toOffset: to)
                        raw = ids.joined(separator: "\n")
                    }
                    .onDelete { offsets in
                        var ids = chosen
                        ids.remove(atOffsets: offsets)
                        raw = ids.joined(separator: "\n")
                    }
            } header: {
                Text("On the screen saver")
            } footer: {
                Text("Up to \(KioskSettings.maxEntities). Drag to reorder, swipe to remove.")
            }
            if chosen.count < KioskSettings.maxEntities {
                let suggested = query.isEmpty ? (onDashboard ?? []).filter { store.existingEntity($0) != nil && !store.isSecondary($0) } : []
                let list = !suggested.isEmpty
                    ? suggested.filter { !chosen.contains($0) }
                    : Self.matches(query, ids: candidates, chosen: chosen, name: name, fullName: { store.entity($0).name })
                Section {
                    ForEach(list, id: \.self) { id in
                        Button {
                            raw = (chosen + [id]).joined(separator: "\n")
                            Telemetry.signal("Settings.kiosk", ["entities": String(chosen.count + 1)])
                        } label: {
                            HStack {
                                row(id)
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Theme.accent)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(!suggested.isEmpty ? "On the start dashboard" : "Add")
                } footer: {
                    if !suggested.isEmpty { Text("Search to find any other entity.") }
                }
            }
        }
        .searchable(text: $query, prompt: Text("Search entities"))
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Entities")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .task(id: store.epoch) { deviceNames = await KioskSettings.deviceNames(store) }
        .task(id: "\(store.epoch)|\(startDashboard?.id ?? "")") {
            guard let d = startDashboard, d.kind == .lovelace,
                  let raw = try? await store.dashboardConfig(d.urlPath),
                  let config = try? await DashboardStrategy.resolve(raw, store: store) else { return }
            onDashboard = KioskSettings.dashboardEntities(config)
        }
    }

    /// The entity's own name, as the screen saver shows it.
    private func name(_ id: String) -> String {
        KioskSettings.entityName(store.entity(id).name, device: store.registry[id]?.deviceID.flatMap { deviceNames[$0] })
    }

    /// Name; under it the current value and the id, so look-alike names can be told apart.
    private func row(_ id: String) -> some View {
        let e = store.entity(id)
        return Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(name(id)).lineLimit(1)
                Text("\(Format.stateText(e)) · \(id)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } icon: {
            Image(systemName: Icons.symbol(mdi: nil, entity: e)).foregroundStyle(Theme.accent)
        }
    }

    /// Not yet chosen, matching the search in the name, the full name (with the device's) or the id (accents ignored);
    /// the first 50, by name.
    static func matches(_ query: String, ids: [String], chosen: [String], name: (String) -> String,
                        fullName: (String) -> String = { _ in "" }) -> [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let taken = Set(chosen)
        let fold: (String) -> String = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
        let fq = fold(q)
        return ids.filter { !taken.contains($0) }
            .map { ($0, name($0)) }
            .filter { q.isEmpty || fold($0.1).contains(fq) || fold($0.0).contains(fq) || fold(fullName($0.0)).contains(fq) }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
            .prefix(50)
            .map(\.0)
    }
}
