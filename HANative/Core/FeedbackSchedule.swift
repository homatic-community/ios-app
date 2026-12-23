import Foundation

/// When the feedback banner offers itself: 2 days after the setup, then 2 days after each new minor version.
/// At most once per version – a tap or ✕ ends it, unanswered it shows twice. Profil → Visszajelzés works any time.
enum FeedbackSchedule {
    enum Trigger: String {
        case autoSetup = "auto_setup", autoVersion = "auto_version", profile
    }

    static let setupAtKey = "feedback_setup_at"
    static let versionKey = "feedback_version"
    static let versionAtKey = "feedback_version_at"
    static let offeredKey = "feedback_offered_version"
    static let shownKey = "feedback_shown_count"
    static let delay: TimeInterval = 2 * 24 * 3600
    static let maxShows = 2

    /// "0.2.3" → "0.2": patch builds don't ask again.
    static func minor(_ version: String) -> String {
        version.split(separator: ".").prefix(2).joined(separator: ".")
    }

    static var currentMinor: String {
        minor(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
    }

    /// Every launch: notes a new version's first day. Already set-up users (no setup date yet) start counting now.
    static func launch(_ d: UserDefaults = .standard, onboarded: Bool, version: String = currentMinor, now: Date = .now) {
        if d.string(forKey: versionKey) != version {
            d.set(version, forKey: versionKey)
            d.set(now, forKey: versionAtKey)
            d.set(0, forKey: shownKey)
        }
        if onboarded, d.object(forKey: setupAtKey) == nil { d.set(now, forKey: setupAtKey) }
    }

    /// The onboarding has just been finished.
    static func setupFinished(_ d: UserDefaults = .standard, now: Date = .now) {
        d.set(now, forKey: setupAtKey)
    }

    /// Signed out: the next setup counts again.
    static func reset(_ d: UserDefaults = .standard) {
        d.removeObject(forKey: setupAtKey)
    }

    /// The banner to offer now, if any.
    static func due(_ d: UserDefaults = .standard, version: String = currentMinor, now: Date = .now) -> Trigger? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["HA_FEEDBACK_DUE"] != nil { return .autoSetup }
        #endif
        guard let setupAt = d.object(forKey: setupAtKey) as? Date,
              let versionAt = d.object(forKey: versionAtKey) as? Date,
              d.string(forKey: offeredKey) != version,
              now.timeIntervalSince(max(setupAt, versionAt)) >= delay else { return nil }
        return d.string(forKey: offeredKey) == nil ? .autoSetup : .autoVersion
    }

    /// The banner appeared; after `maxShows` unanswered ones the version counts as offered.
    static func shown(_ d: UserDefaults = .standard, version: String = currentMinor) {
        let n = d.integer(forKey: shownKey) + 1
        d.set(n, forKey: shownKey)
        if n >= maxShows { d.set(version, forKey: offeredKey) }
    }

    /// Tapped or dismissed: not again for this version.
    static func answered(_ d: UserDefaults = .standard, version: String = currentMinor) {
        d.set(version, forKey: offeredKey)
    }
}

extension FeedbackSchedule.Trigger: Identifiable {
    var id: String { rawValue }
}
