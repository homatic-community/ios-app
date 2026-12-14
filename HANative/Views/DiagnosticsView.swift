import SwiftUI

/// The app's log since launch (connection, dashboards, actions, push), filterable and shareable as text.
struct DiagnosticsView: View {
    /// Fixed lines and reports instead of the log / MetricKit files (catalog).
    var preset: [AppLog.Line]?
    var presetReports: [MetricReports.Report]?
    @State private var lines: [AppLog.Line]?
    @State private var reports: [MetricReports.Report] = []
    @State private var metricsOn = MetricReports.isEnabled
    @State private var telemetryOn = Telemetry.isEnabled
    @State private var error: String?
    @State private var category = "all"
    @State private var errorsOnly = false

    private static let categories = ["all", "connection", "dashboard", "actions", "push", "metrics"]

    private var shown: [AppLog.Line] {
        (lines ?? []).filter { l in
            (category == "all" || l.category == category) && (!errorsOnly || l.level == "error" || l.level == "fault")
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("Anonymous usage statistics", isOn: $telemetryOn)
            } footer: {
                Text("Which features and settings are used, where setup gets stuck, which card types are missing. Never names, addresses, Wi-Fi names or entity IDs.")
            }
            Section {
                Toggle("Daily reports (MetricKit)", isOn: $metricsOn)
                ForEach(reports) { r in
                    ShareLink(item: r.url) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(r.kind == .diagnostics ? "Error report" : "Daily metrics")
                                Spacer()
                                Text(r.end, format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
                            }
                            Text(r.summary).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tint(.primary)
                }
            } footer: {
                Text("Crashes, hangs, launch time and battery use, collected by iOS about once a day. They stay on this phone until you share one; turning this off deletes them.")
            }
            Section {
                Picker("Category", selection: $category) {
                    ForEach(Self.categories, id: \.self) { c in
                        Text(c == "all" ? String(localized: "All") : c).tag(c)
                    }
                }
                Toggle("Errors only", isOn: $errorsOnly)
            } footer: {
                Text("Since the app was last started. Tokens and full addresses are never logged.")
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            } else if let lines {
                Section("\(shown.count) of \(lines.count)") {
                    ForEach(shown.reversed()) { l in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(l.date, format: .dateTime.hour().minute().second())
                                Text(l.category)
                                if l.level == "error" || l.level == "fault" { Text(l.level).foregroundStyle(.red) }
                            }
                            .foregroundStyle(.secondary)
                            Text(l.text)
                        }
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    }
                }
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: AppLog.export(shown)) { Image(systemName: "square.and.arrow.up") }
                    .disabled(shown.isEmpty)
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: telemetryOn) { _, on in Telemetry.isEnabled = on }
        .onAppear { if preset == nil { Telemetry.signal("Feature.diagnostics") } }
        .onChange(of: metricsOn) { _, on in
            MetricReports.isEnabled = on
            if !on { reports = [] }
        }
    }

    private func load() async {
        if let preset { lines = preset; reports = presetReports ?? []; return }
        reports = await Task.detached { MetricReports.reports() }.value
        do {
            lines = try await Task.detached(priority: .userInitiated) { try AppLog.recent() }.value
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
