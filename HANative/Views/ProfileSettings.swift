import SwiftUI

/// Profile → Appearance: dark / light / system as a checkmark list, then the in-app text size.
struct AppearanceSettingsView: View {
    @AppStorage(Appearance.key) private var appearance = Appearance.dark.rawValue
    @AppStorage(TextSize.key) private var textSize = TextSize.system.rawValue

    var body: some View {
        Form {
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .onChange(of: appearance) { _, a in Telemetry.signal("Settings.appearance", ["value": a]) }
            Section {
                Picker("Text size", selection: $textSize) {
                    ForEach(TextSize.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: textSize) { _, t in Telemetry.signal("Settings.textSize", ["value": t.isEmpty ? "system" : t]) }
            } footer: {
                Text("A smaller size fits more on the dashboard. System follows the iOS text size.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Profile → Language: system / a fixed language; takes effect after a restart.
struct LanguageSettingsView: View {
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system.rawValue

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .onChange(of: language) { _, l in
                    AppLanguage.apply(l)
                    Telemetry.signal("Settings.language", ["value": l])
                }
            } footer: {
                if language != AppLanguage.atLaunch.rawValue {
                    Text("The new language takes effect after the app is restarted.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Language")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension HAConnection {
    /// Full status for the server page ("Connected · Local", or the error message).
    var statusText: String {
        switch status {
        case .connected: return String(localized: "Connected") + (route.map { " · \($0.title)" } ?? "")
        case .connecting: return String(localized: "Connecting…")
        case .disconnected: return String(localized: "Disconnected")
        case .failed(let m): return m
        }
    }

    /// One word for the Profile row: the route when connected.
    var shortStatus: String {
        switch status {
        case .connected: return route?.title ?? String(localized: "Connected")
        case .connecting: return String(localized: "Connecting…")
        case .disconnected, .failed: return String(localized: "Disconnected")
        }
    }
}
