import Foundation
import MetricKit

/// MetricKit reports: daily metrics (exits, hangs, launch, battery…) and diagnostics (crashes, hangs, CPU / disk
/// exceptions with call stacks). Kept on the device only – the last 30 as JSON in Application Support/MetricKit –
/// and shown / shared from Diagnostics. On by default; turning it off also deletes the kept reports.
final class MetricReports: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = MetricReports()
    static let enabledKey = "metricKitEnabled"
    private static let keep = 30

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey); shared.apply()
            Telemetry.signalFromAnywhere("Settings.metricKit", ["on": String(newValue)])
        }
    }

    struct Report: Identifiable, Hashable {
        enum Kind: String { case metrics, diagnostics }
        let url: URL
        let kind: Kind
        let begin: Date
        let end: Date
        let summary: String
        var id: URL { url }
    }

    private var subscribed = false
    private let lock = NSLock()

    /// Subscribes or unsubscribes to match the setting (app launch, toggle).
    func apply() {
        lock.lock(); defer { lock.unlock() }
        if Self.isEnabled, !subscribed {
            MXMetricManager.shared.add(self)
            subscribed = true
        } else if !Self.isEnabled, subscribed {
            MXMetricManager.shared.remove(self)
            subscribed = false
            try? FileManager.default.removeItem(at: Self.directory)
        }
    }

    // MARK: - MXMetricManagerSubscriber (called on a background queue, about once a day)

    func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads {
            let exits = p.applicationExitMetrics?.foregroundExitData
            var parts = ["\(p.latestApplicationVersion)"]
            if let exits {
                parts.append("foreground exits: \(exits.cumulativeAbnormalExitCount) abnormal, \(exits.cumulativeMemoryResourceLimitExitCount) memory, \(exits.cumulativeAppWatchdogExitCount) watchdog")
            }
            save(.metrics, p.jsonRepresentation(), begin: p.timeStampBegin, end: p.timeStampEnd, summary: parts.joined(separator: " · "))
            if let exits {
                Telemetry.signalFromAnywhere("MetricKit.exits", ["abnormal": String(exits.cumulativeAbnormalExitCount),
                                                                 "memory": String(exits.cumulativeMemoryResourceLimitExitCount),
                                                                 "watchdog": String(exits.cumulativeAppWatchdogExitCount)])
            }
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            let counts: [(String, Int)] = [
                ("crash", p.crashDiagnostics?.count ?? 0), ("hang", p.hangDiagnostics?.count ?? 0),
                ("CPU", p.cpuExceptionDiagnostics?.count ?? 0), ("disk write", p.diskWriteExceptionDiagnostics?.count ?? 0),
                ("slow launch", p.appLaunchDiagnostics?.count ?? 0),
            ]
            let summary = counts.filter { $0.1 > 0 }.map { "\($0.1) \($0.0)" }.joined(separator: ", ")
            save(.diagnostics, p.jsonRepresentation(), begin: p.timeStampBegin, end: p.timeStampEnd,
                 summary: summary.isEmpty ? "–" : summary)
            // Counts only; the call stacks stay in the file.
            Telemetry.signalFromAnywhere("MetricKit.diagnostics", Dictionary(uniqueKeysWithValues: counts.map { ($0.0, String($0.1)) }))
        }
    }

    // MARK: - Storage

    private static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("MetricKit", isDirectory: true)
    }

    /// Wrapped as {kind, begin, end, summary, payload}: sharing gives the whole file; the list reads the small
    /// `.header` file next to it. The payload's bytes go in as they are: its call stack trees nest hundreds of levels
    /// deep, and re-serialising them (recursive, on MetricKit's small background stack) overflowed the stack.
    private func save(_ kind: Report.Kind, _ payload: Data, begin: Date, end: Date, summary: String) {
        guard Self.isEnabled else { return }
        AppLog.metrics.notice("\(kind.rawValue, privacy: .public) report: \(summary, privacy: .public)")
        let header: [String: Any] = ["kind": kind.rawValue, "begin": begin.timeIntervalSince1970,
                                     "end": end.timeIntervalSince1970, "summary": summary]
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let name = "\(kind.rawValue)-\(Int(end.timeIntervalSince1970))-\(UUID().uuidString.prefix(6))"
            let headerData = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
            let url = Self.directory.appendingPathComponent(name + ".json")
            try Self.wrap(headerData, payload).write(to: url, options: [.atomic, .completeFileProtection])
            try headerData.write(to: Self.headerURL(url), options: [.atomic, .completeFileProtection])
            for old in Self.reports().dropFirst(Self.keep) {
                try? FileManager.default.removeItem(at: old.url)
                try? FileManager.default.removeItem(at: Self.headerURL(old.url))
            }
        } catch {
            AppLog.metrics.error("saving the report failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `{header…, "payload": <payload bytes>}` without parsing the payload.
    static func wrap(_ header: Data, _ payload: Data) -> Data {
        var out = header.dropLast()   // the closing }
        out.append(contentsOf: Array(#","payload":"#.utf8))
        out.append(payload.isEmpty ? Data("{}".utf8) : payload)
        out.append(UInt8(ascii: "}"))
        return Data(out)
    }

    private static func headerURL(_ report: URL) -> URL {
        report.deletingPathExtension().appendingPathExtension("header")
    }

    /// Kept reports, newest first.
    static func reports() -> [Report] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url -> Report? in
            // Reports saved before the header files: the whole file.
            guard let data = (try? Data(contentsOf: headerURL(url))) ?? (try? Data(contentsOf: url)),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let kind = (j["kind"] as? String).flatMap(Report.Kind.init),
                  let begin = j["begin"] as? Double, let end = j["end"] as? Double else { return nil }
            return Report(url: url, kind: kind, begin: Date(timeIntervalSince1970: begin), end: Date(timeIntervalSince1970: end),
                          summary: j["summary"] as? String ?? "")
        }
        .sorted { $0.end > $1.end }
    }
}
