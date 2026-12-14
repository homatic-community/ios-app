import SwiftUI

/// Push notifications: a drawn phone with a sample alert, three benefits, and the button that asks iOS and registers
/// the phone in HA (`PushManager.enable`). Refused → a way to iOS Settings.
struct OnboardingPushStep: View {
    enum Permission { case notAsked, on, denied }

    let nav: OnboardingNav
    /// nil: read from `PushManager` (the app); a fixed state for stories.
    var preset: Permission?
    var userName: () async -> String = { "" }
    private var push: PushManager { .shared }

    init(nav: OnboardingNav, preset: Permission? = nil, live: Bool = false, userName: @escaping () async -> String = { "" }) {
        self.nav = nav
        self.preset = live ? nil : preset ?? .notAsked
        self.userName = userName
    }

    private var state: Permission {
        if let preset { return preset }
        if push.isOn { return .on }
        return push.permission == .denied ? .denied : .notAsked
    }

    var body: some View {
        let state = state
        OnboardingPage(nav: nav, primary: state == .notAsked ? "Enable push notifications" : "Continue",
                       primaryBusy: preset == nil && push.busy,
                       action: { state == .notAsked ? enable() : nav.next() },
                       later: state == .notAsked ? {
                           Telemetry.signal("Onboarding.skipped", ["step": "push"])
                           nav.next()
                       } : nil) {
            PhoneMockup()
                .padding(.top, 4)
            OnboardingTitle(title: "Notifications", subtitle: "Your automations reach you even when the app is closed.")
            VStack(spacing: 14) {
                BenefitRow(symbol: "exclamationmark.triangle", title: "Alerts from automations",
                           detail: "Leaks, doors, alarms – the moment they happen")
                BenefitRow(symbol: "hand.tap", title: "Buttons in the notification",
                           detail: "Answer without opening the app")
                BenefitRow(symbol: "arrow.up.forward.app", title: "Straight to the device",
                           detail: "A tap opens the right entity")
            }
            switch state {
            case .on:
                EnabledBadge()
            case .denied:
                VStack(spacing: 8) {
                    Text("Notifications are turned off for Homatic in iOS Settings.")
                        .font(Typo.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Open in Settings") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                    .buttonStyle(.bordered)
                }
            case .notAsked:
                Text("Adds this phone to Home Assistant as a device, so automations can send notifications to Homatic.")
                    .font(Typo.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if preset == nil, let e = push.error {
                    Text(e).font(Typo.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                }
            }
        }
        .task { if preset == nil { await push.refreshPermission() } }
    }

    private func enable() {
        guard preset == nil else { return }
        Task { await push.enable(userName: await userName()) }
    }
}

/// A phone outline with the time and one Homatic notification – vector, follows light / dark.
struct PhoneMockup: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let screen = RoundedRectangle(cornerRadius: 30, style: .continuous)
        ZStack(alignment: .top) {
            screen.fill(LinearGradient(colors: [Theme.accent.opacity(0.35), Theme.violet.opacity(0.25), Theme.cyan.opacity(0.15)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            VStack(spacing: 10) {
                Capsule().fill(.black).frame(width: 70, height: 20).padding(.top, 9)
                Text(verbatim: "9:41")
                    .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.95))
                notification
                    .padding(.horizontal, 10)
            }
        }
        .frame(width: 236, height: 190)
        .clipShape(screen)
        .overlay(screen.strokeBorder(scheme == .dark ? Color.white.opacity(0.35) : Color.black.opacity(0.75), lineWidth: 6))
        .mask(LinearGradient(colors: [.black, .black, .black.opacity(0)], startPoint: .top, endPoint: .bottom))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Water leak in the boiler room!"))
    }

    private var notification: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(red: 0.06, green: 0.10, blue: 0.21))
                FlowingHouseMark(animates: false, glow: 2).padding(5)
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: "Homatic").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("now").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text("Water leak in the boiler room!").font(.system(size: 12, weight: .semibold))
                Text("The leak sensor detected water.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
