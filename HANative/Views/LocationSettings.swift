import CoreLocation
import SwiftUI

/// Profile → Location: this phone's location in Home Assistant (zones, `person`).
struct LocationSettingsView: View {
    /// nil: the live state; fixed for stories.
    var preset: LocationSection.Preset?

    var body: some View {
        Form { LocationSection(preset: preset) }
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .navigationTitle("Location")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Location tracking (`LocationTracker`). Turning it on registers this phone as a device in HA (or reuses the
/// notifications one), so it is never done without the user asking.
struct LocationSection: View {
    struct Preset {
        var enabled: Bool
        var authorization: CLAuthorizationStatus
        var registration: PushRegistration?
        var zones = 0
        var lastReport: Date?
    }

    var preset: Preset?
    @Environment(HAStore.self) private var store
    private var tracker: LocationTracker { .shared }
    private var enabled: Bool { preset?.enabled ?? tracker.isEnabled }
    private var authorization: CLAuthorizationStatus { preset?.authorization ?? tracker.authorization }
    private var registration: PushRegistration? { preset.map(\.registration) ?? PushManager.shared.registration }
    private var zones: Int { preset?.zones ?? tracker.zones.count }
    private var lastReport: Date? { preset.map(\.lastReport) ?? tracker.lastReport }
    private var denied: Bool { [.denied, .restricted].contains(authorization) }

    var body: some View {
        Section {
            if enabled {
                if let r = registration { LabeledContent("Tracker", value: r.trackerEntity) }
                LabeledContent("Permission", value: authorization == .authorizedAlways
                               ? String(localized: "Always") : denied ? String(localized: "Off")
                               : String(localized: "While using the app"))
                if authorization != .authorizedAlways { openSettings }
                LabeledContent("Zones watched", value: "\(zones)")
                LabeledContent("Last sent") {
                    if let lastReport { Text(lastReport.formatted(.relative(presentation: .named))) } else { Text("Not yet") }
                }
                Button { Task { await tracker.sendNow() } } label: {
                    HStack {
                        Label("Send location now", systemImage: "location.fill")
                        if tracker.busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(tracker.busy)
                Button("Turn off", role: .destructive) { tracker.disable() }
            } else if denied {
                openSettings
            } else {
                Button { Task { await tracker.enable(userName: await userName()) } } label: {
                    HStack {
                        Label("Turn on location", systemImage: "location")
                        if tracker.busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(tracker.busy)
            }
            if let e = tracker.error, preset == nil { Text(e).foregroundStyle(.red) }
        } header: { Text("Location") } footer: { footer }
    }

    private var openSettings: some View {
        Button("Open iOS Settings") {
            if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
        }
    }

    private var footer: Text {
        if !enabled {
            return Text("Sends this phone's location to Home Assistant, also in the background, so zones and people know when you arrive or leave. Only on zone changes and bigger moves – no continuous GPS.")
        }
        if authorization != .authorizedAlways {
            return Text("Set Location to “Always” in iOS Settings, otherwise arrivals and departures are only seen while the app is open.")
        }
        return Text("In Home Assistant, add the tracker to your person (Settings → People), so zone automations see you.")
    }

    /// The signed-in HA user's display name ("Istvan Makary"); empty if it can't be read.
    private func userName() async -> String {
        (try? await store.connection.command(.object(["type": .string("auth/current_user")])))?["name"]?.string ?? ""
    }
}
