import SwiftUI
import UserNotifications

/// Profile → Notifications: push from Home Assistant on this phone.
struct NotificationSettingsView: View {
    /// nil: the live state; fixed for stories.
    var preset: NotificationsSection.Preset?

    var body: some View {
        Form { NotificationsSection(preset: preset) }
            .scrollContentBackground(.hidden)
            .background(AppBackground())
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Push notifications from Home Assistant (`notify.mobile_app_homatic`). Turning them on registers this phone as a
/// device in HA, so it is never done without the user asking.
struct NotificationsSection: View {
    struct Preset {
        var registration: PushRegistration?
        var permission: UNAuthorizationStatus
    }

    var preset: Preset?
    @Environment(HAStore.self) private var store
    private var push: PushManager { .shared }
    private var registration: PushRegistration? { preset.map(\.registration) ?? push.registration }
    private var permission: UNAuthorizationStatus { preset?.permission ?? push.permission }
    private var isOn: Bool { PushManager.isOn(registered: registration?.pushToken != nil, permission: permission) }

    var body: some View {
        Section {
            if let r = registration, isOn {
                LabeledContent("Service", value: "notify.\(r.service)")
                Button { Task { await push.sendTest() } } label: { Label("Send test notification", systemImage: "bell.badge") }
                    .disabled(push.busy)
                Button("Turn off", role: .destructive) { push.disable() }
            } else if permission == .denied {
                Button("Open iOS Settings") {
                    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                }
                if registration?.pushToken != nil { Button("Turn off", role: .destructive) { push.disable() } }
            } else {
                Button { Task { await push.enable(userName: await userName()) } } label: {
                    HStack {
                        Label("Turn on notifications", systemImage: "bell")
                        if push.busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(push.busy)
            }
            if let e = push.error { Text(e).foregroundStyle(.red) }
        } header: { Text("Notifications") } footer: {
            Text(!isOn
                 ? "Adds this phone to Home Assistant as a device, so automations can send notifications to Homatic."
                 : "To stop for good, also delete the Homatic device in Home Assistant (Settings → Devices).")
        }
        .task { if preset == nil { await push.refreshPermission() } }
    }

    /// The signed-in HA user's display name ("Istvan Makary"); empty if it can't be read.
    private func userName() async -> String {
        (try? await store.connection.command(.object(["type": .string("auth/current_user")])))?["name"]?.string ?? ""
    }
}
