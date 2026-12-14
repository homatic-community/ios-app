import Foundation
import OSLog

/// Unified logging (os.Logger): Console.app on a Mac with the phone attached (subsystem `com.istvanmakary.homatic`),
/// and the in-app Diagnostics page (`AppLog.recent`). Never log tokens or full URLs (camera / media URLs carry tokens) – hosts only.
enum AppLog {
    static let subsystem = "com.istvanmakary.homatic"
    static let connection = Logger(subsystem: subsystem, category: "connection")
    static let dashboard = Logger(subsystem: subsystem, category: "dashboard")
    static let actions = Logger(subsystem: subsystem, category: "actions")
    static let metrics = Logger(subsystem: subsystem, category: "metrics")

    struct Line: Identifiable, Hashable {
        let id: Int
        let date: Date
        let category: String
        let level: String
        let text: String
    }

    /// This app process's log lines since launch, oldest first (iOS only exposes the current process).
    static func recent(limit: Int = 2000) throws -> [Line] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(matching: NSPredicate(format: "subsystem == %@", subsystem))
        let lines = entries.compactMap { $0 as? OSLogEntryLog }.suffix(limit)
        return lines.enumerated().map { i, e in
            Line(id: i, date: e.date, category: e.category, level: levelName(e.level), text: e.composedMessage)
        }
    }

    private static func levelName(_ l: OSLogEntryLog.Level) -> String {
        switch l {
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        default: return "-"
        }
    }

    /// Plain-text export for sharing.
    static func export(_ lines: [Line]) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let info = Bundle.main.infoDictionary
        let header = "Homatic \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))\n"
        return header + lines.map { "\(f.string(from: $0.date)) [\($0.category)] \($0.level == "notice" ? "" : $0.level + ": ")\($0.text)" }
            .joined(separator: "\n")
    }
}
