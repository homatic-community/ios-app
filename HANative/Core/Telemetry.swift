import AuthenticationServices
import Foundation
import TelemetryDeck

/// Anonymous usage statistics (TelemetryDeck): where onboarding stalls, demo vs own server, which features and settings
/// are used, which card types are missing, what kind of errors happen. Only fixed signal names, counts, card types,
/// domains and error kinds – never entity ids / names, addresses, Wi-Fi names, tokens or server error texts.
/// The App ID comes from the git-ignored `HANative/Secrets.plist` (`TelemetryDeckAppID`); without it nothing is sent.
/// On by default, off in Profile → Diagnostics. The SDK marks Debug / TestFlight signals as test data.
@MainActor
enum Telemetry {
    static let enabledKey = "telemetryEnabled"
    /// "own" / "demo" / "none": sent with every signal.
    static var server = "none"

    private static var started = false
    private static var sentOnce: Set<String> = []

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            if !newValue { signal("Settings.telemetry", ["on": "false"]) }
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if newValue { start(); signal("Settings.telemetry", ["on": "true"]) } else { stop() }
        }
    }

    static var appID: String? {
        guard let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
              let dict = NSDictionary(contentsOf: url), let id = dict["TelemetryDeckAppID"] as? String,
              !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return id
    }

    /// App launch (and turning it back on).
    static func start() {
        guard !started, isEnabled, let appID else { return }
        #if DEBUG
        // Catalog / screenshot runs and unit tests: nothing to count.
        if ProcessInfo.processInfo.environment["HA_STORY"] != nil || NSClassFromString("XCTestCase") != nil { return }
        #endif
        let config = TelemetryDeck.Config(appID: appID)
        config.defaultSignalPrefix = "Homatic."
        TelemetryDeck.initialize(config: config)
        started = true
        AppLog.metrics.notice("telemetry on")
    }

    private static func stop() {
        guard started else { return }
        TelemetryDeck.terminate()
        started = false
        AppLog.metrics.notice("telemetry off")
    }

    static func signal(_ name: String, _ parameters: [String: String] = [:], value: Double? = nil) {
        guard started else { return }
        var p = parameters
        p["server"] = server
        TelemetryDeck.signal(name, parameters: p, floatValue: value)
    }

    /// At most once per app launch per `key` (default: the name) – for things a screen would report on every appear.
    static func once(_ name: String, key: String? = nil, _ parameters: [String: String] = [:], value: Double? = nil) {
        guard sentOnce.insert(key ?? name).inserted else { return }
        signal(name, parameters, value: value)
    }

    /// Also for background callers (MetricKit).
    nonisolated static func signalFromAnywhere(_ name: String, _ parameters: [String: String] = [:]) {
        Task { @MainActor in signal(name, parameters) }
    }

    static func setServer(_ c: Credentials?) {
        server = c == nil ? "none" : c?.remoteURL == DemoServer.url ? "demo" : "own"
    }

    /// The kind of an error, without its text (which may hold addresses or server messages).
    nonisolated static func kind(_ error: Error) -> String {
        switch error {
        case let e as URLError: return "url.\(e.code.rawValue)"
        case let e as HAError:
            switch e {
            case .notConnected: return "notConnected"
            case .authFailed: return "authFailed"
            case .server: return "server"
            case .configNotFound: return "configNotFound"
            case .timeout: return "timeout"
            case .notHome: return "notHome"
            case .unauthorized: return "unauthorized"
            case .notFound: return "notFound"
            case .unknownCommand: return "unknownCommand"
            }
        case let e as ASWebAuthenticationSessionError: return "webAuth.\(e.code.rawValue)"
        case is DashboardStrategy.Unsupported: return "unsupportedStrategy"
        default:
            // Bridged system errors (the web socket's mostly) arrive as plain NSErrors: domain + code, from a fixed
            // list so no unexpected string leaves the app.
            let e = error as NSError
            switch e.domain {
            case NSPOSIXErrorDomain: return "posix.\(e.code)"
            case NSURLErrorDomain: return "url.\(e.code)"
            case NSOSStatusErrorDomain: return "os.\(e.code)"
            case NSCocoaErrorDomain: return "cocoa.\(e.code)"
            // The app's own Swift errors bridge with a "HANative.<Type>" domain: their type name, as before.
            default: return e.domain.hasPrefix("HANative.") ? String(describing: type(of: error)) : "other.\(e.code)"
            }
        }
    }

    /// A card type to report: core types and public community cards (HACS, homatic-plugins) as they are; any other
    /// `custom:` type – maybe a card written for one home – as `custom:(other)`; none as `(missing)`.
    nonisolated static func cardType(_ type: String) -> String {
        guard !type.isEmpty else { return "(missing)" }
        guard type.hasPrefix("custom:") else { return type }
        return KnownCardTypes.names.contains(String(type.dropFirst(7)).lowercased()) ? type : "custom:(other)"
    }

    /// 0, 1–9, 10–99, 100–499, 500–999, 1000+: counts that don't fingerprint a home.
    nonisolated static func bucket(_ n: Int) -> String {
        switch n {
        case 0: return "0"
        case 1..<10: return "1-9"
        case 10..<100: return "10-99"
        case 100..<500: return "100-499"
        case 500..<1000: return "500-999"
        default: return "1000+"
        }
    }
}
