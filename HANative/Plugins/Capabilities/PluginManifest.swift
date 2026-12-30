import Foundation

/// `manifest.json` (schema: homatic-sdk/schemas/manifest.schema.json). Strings from it are untrusted: shown
/// through `PluginText.sanitize`, never as markdown.
struct PluginManifest: Equatable {
    let id: String
    let name: String
    let version: String
    let description: String
    let author: String
    let license: String
    let source: String
    let cardTypes: [String]
    let rowTypes: [String]
    let featureTypes: [String]
    /// `cardChrome: "none"` (SDK 0.2.6): no card background around the plugin (container cards).
    let bare: Bool
    let sdk: String
    /// Kept as JSON: compared exactly against the signed index entry, and flattened for consent.
    let permissions: JSON

    init(_ j: JSON) throws {
        func s(_ k: String, _ max: Int) throws -> String {
            guard let v = j[k]?.string, !v.isEmpty, v.count <= max else { throw PluginError.invalid("manifest \(k)") }
            return v
        }
        id = try s("id", 40)
        guard id.range(of: "^[a-z][a-z0-9-]{1,39}$", options: .regularExpression) != nil else { throw PluginError.invalid("manifest id") }
        name = try s("name", 40)
        version = try s("version", 20)
        guard SemVer(version) != nil else { throw PluginError.invalid("manifest version") }
        description = try s("description", 280)
        author = j["author"]?["name"]?.string ?? j["author"]?.string ?? "?"
        license = try s("license", 40)
        source = try s("source", 200)
        guard source.hasPrefix("https://") else { throw PluginError.invalid("manifest source") }
        cardTypes = (j["cardTypes"]?.array ?? []).compactMap(\.string).filter { $0.hasPrefix("custom:") }
        guard !cardTypes.isEmpty else { throw PluginError.invalid("manifest cardTypes") }
        rowTypes = (j["rowTypes"]?.array ?? []).compactMap(\.string).filter { $0.hasPrefix("custom:") }
        featureTypes = (j["featureTypes"]?.array ?? []).compactMap(\.string).filter { $0.hasPrefix("custom:") }
        bare = j["cardChrome"]?.string == "none"
        sdk = try s("sdk", 40)
        permissions = j["permissions"] ?? [:]
    }

    var storageCap: Int { min(permissions["storage"]?.int ?? 0, 65_536) }
    var services: [String] { (permissions["services"]?.array ?? []).compactMap(\.string) }
    var integrations: [String] { (permissions["integrations"]?.array ?? []).compactMap(\.string) }
}

/// x.y.z, and the range forms manifests use (exact, ^, ~, comparators).
struct SemVer: Comparable, Hashable, CustomStringConvertible {
    let major: Int, minor: Int, patch: Int

    init?(_ s: String) {
        let p = s.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard p.count == 3, let a = p[0], let b = p[1], let c = p[2], a >= 0, b >= 0, c >= 0 else { return nil }
        (major, minor, patch) = (a, b, c)
    }

    var description: String { "\(major).\(minor).\(patch)" }
    static func < (l: SemVer, r: SemVer) -> Bool { (l.major, l.minor, l.patch) < (r.major, r.minor, r.patch) }

    /// `range` like "^0.1.0", "~1.2.0", ">=0.1.0 <0.3.0", "1.0.0". Unparseable → false.
    func satisfies(_ range: String) -> Bool {
        var ok = true, any = false
        for part in range.split(separator: " ") {
            any = true
            var p = String(part)
            if p.hasPrefix("^"), let v = SemVer(String(p.dropFirst())) {
                let upper = v.major > 0 ? SemVer("\(v.major + 1).0.0")! : v.minor > 0 ? SemVer("0.\(v.minor + 1).0")! : SemVer("0.0.\(v.patch + 1)")!
                ok = ok && self >= v && self < upper
                continue
            }
            if p.hasPrefix("~"), let v = SemVer(String(p.dropFirst())) {
                ok = ok && self >= v && self < SemVer("\(v.major).\(v.minor + 1).0")!
                continue
            }
            var op = "="
            for o in [">=", "<=", ">", "<", "="] where p.hasPrefix(o) { op = o; p = String(p.dropFirst(o.count)); break }
            guard let v = SemVer(p) else { return false }
            switch op {
            case ">=": ok = ok && self >= v
            case "<=": ok = ok && self <= v
            case ">": ok = ok && self > v
            case "<": ok = ok && self < v
            default: ok = ok && self == v
            }
        }
        return any && ok
    }
}
