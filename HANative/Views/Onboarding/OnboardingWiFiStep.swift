import SwiftUI

/// Home Wi-Fi: with location access iOS reveals the current network's name, which becomes a home network
/// (local address there, remote elsewhere). iOS can't list networks or their strength, so another one is typed in.
struct OnboardingWiFiStep: View {
    let nav: OnboardingNav
    /// Reads permission / the current network on appear; off for stories (state comes from `preset`).
    var live = false
    /// Saved with "Continue"; "Later" leaves the server's list as it was.
    let onSave: ([String]) -> Void
    @State private var ssids: [String]
    @State private var granted: Bool
    @State private var denied: Bool
    /// The current network's name; nil: not read yet / not on Wi-Fi.
    @State private var current: String?
    @State private var reading = false
    @State private var manual = ""

    init(nav: OnboardingNav, saved: [String], granted: Bool = false, denied: Bool = false, current: String? = nil,
         live: Bool = false, onSave: @escaping ([String]) -> Void) {
        self.nav = nav
        self.live = live
        self.onSave = onSave
        _ssids = State(initialValue: saved)
        _granted = State(initialValue: granted)
        _denied = State(initialValue: denied)
        _current = State(initialValue: current)
    }

    var body: some View {
        OnboardingPage(nav: nav, primary: "Continue", action: { onSave(ssids); nav.next() }, later: {
            Telemetry.signal("Onboarding.skipped", ["step": "wifi"])
            nav.next()
        }) {
            IconTile(symbol: "wifi", size: 52, ring: true)
            OnboardingTitle(title: "Home network", subtitle: "Homatic picks the fastest connection by itself.")
            // Once access is given, the networks take the explanation's place (it all fits on one screen).
            if !granted {
                VStack(spacing: 14) {
                    BenefitRow(symbol: "house.and.flag", title: "Recognises your home network", detail: "By its Wi-Fi name")
                    BenefitRow(symbol: "bolt.horizontal", title: "Local at home", detail: "Fast, direct connection to your server")
                    BenefitRow(symbol: "globe", title: "Remote elsewhere", detail: "Over your remote address, securely")
                }
            }
            locationRow
            if granted { networks }
        }
        .task {
            guard live else { return }
            granted = LocationAccess.shared.granted
            denied = LocationAccess.shared.denied
            if granted { await readCurrent() }
        }
    }

    private var locationRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                IconTile(symbol: "location.fill", size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Allow location access").font(Typo.cardTitle)
                    Text("iOS only reveals the Wi-Fi name with it").font(Typo.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if granted {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                        .accessibilityLabel(Text("Enabled"))
                } else {
                    Toggle("Allow location access", isOn: Binding(get: { false }, set: { on in
                        if on { Task { await request() } }
                    }))
                    .labelsHidden()
                    .tint(Theme.accent)
                    .disabled(reading)
                }
            }
            if denied && !granted {
                HStack {
                    Text("Location access is off for Homatic.").font(Typo.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open iOS Settings", action: openSettings).font(Typo.caption)
                }
            }
        }
        .onboardingCard()
    }

    private var networks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your home Wi-Fi").font(Typo.header).foregroundStyle(.secondary)
            if let current {
                network(current, detail: String(localized: "Current network"))
            } else if reading {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Label("Not on Wi-Fi right now", systemImage: "wifi.slash")
                    .font(Typo.rowName).foregroundStyle(.secondary)
            }
            ForEach(ssids.filter { $0 != current }, id: \.self) { network($0, detail: nil) }
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "plus.circle").foregroundStyle(Theme.accent)
                TextField("Other network", text: $manual)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(addManual)
                if !manual.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Add", action: addManual).font(Typo.cardTitle)
                }
            }
            .font(Typo.rowName)
        }
        .onboardingCard()
    }

    /// Tap toggles whether it counts as home.
    private func network(_ name: String, detail: String?) -> some View {
        let on = ssids.contains(name)
        return Button {
            if on { ssids.removeAll { $0 == name } } else { ssids = Onboarding.adding(name, to: ssids) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "wifi").foregroundStyle(Theme.accentGradient).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).font(Typo.cardTitle)
                    if let detail { Text(detail).font(Typo.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func request() async {
        reading = true; defer { reading = false }
        granted = await LocationAccess.shared.request()
        denied = !granted
        if granted { await readCurrent() }
    }

    /// The current network is taken as home unless the user already picked some.
    private func readCurrent() async {
        reading = true; defer { reading = false }
        current = await WiFi.currentSSID()
        if let current, ssids.isEmpty { ssids = Onboarding.adding(current, to: ssids) }
    }

    private func addManual() {
        ssids = Onboarding.adding(manual, to: ssids)
        manual = ""
    }

    private func openSettings() {
        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
    }
}
