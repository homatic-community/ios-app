import CryptoKit
import Foundation

/// One published plugin version, as signed into the index. What the consent sheet shows comes from here, and must
/// equal the manifest inside the verified artifact exactly.
struct RegistryEntry: Equatable, Identifiable {
    let id: String
    let version: SemVer
    let name: String
    let description: String
    let author: String
    let license: String
    let source: String
    let catalog: String?
    let cardTypes: [String]
    /// SDK 0.2 mount points: entities-card rows and tile features this plugin renders.
    let rowTypes: [String]
    let featureTypes: [String]
    let sdk: String
    let permissions: JSON
    let path: String
    let sha256: String
    let size: Int
    let kid: String
    let sig: String

    var key: String { "\(id)@\(version)" }

    init?(_ j: JSON) {
        guard let id = j["id"]?.string, let v = j["version"]?.string.flatMap(SemVer.init), let name = j["name"]?.string,
              let path = j["path"]?.string, let sha = j["sha256"]?.string, sha.count == 64, let size = j["size"]?.int,
              let kid = j["kid"]?.string, let sig = j["sig"]?.string, let sdk = j["sdk"]?.string else { return nil }
        // Artifacts live at a fixed place; an index can't point the app anywhere else.
        guard path == "plugins/\(id)/\(v)/plugin.tgz" else { return nil }
        self.id = id
        version = v
        self.name = PluginText.sanitize(name, max: 40, keepNewlines: false)
        description = PluginText.sanitize(j["description"]?.string ?? "", max: 280)
        author = PluginText.sanitize(j["author"]?["name"]?.string ?? "?", max: 60, keepNewlines: false)
        license = PluginText.sanitize(j["license"]?.string ?? "?", max: 40, keepNewlines: false)
        source = j["source"]?.string ?? ""
        catalog = j["catalog"]?.string
        cardTypes = (j["cardTypes"]?.array ?? []).compactMap(\.string)
        rowTypes = (j["rowTypes"]?.array ?? []).compactMap(\.string)
        featureTypes = (j["featureTypes"]?.array ?? []).compactMap(\.string)
        self.sdk = sdk
        permissions = j["permissions"] ?? [:]
        self.path = path
        sha256 = sha
        self.size = size
        self.kid = kid
        self.sig = sig
    }

    /// Host of the source URL, shown verbatim in the consent sheet.
    var sourceHost: String { URL(string: source)?.host ?? source }
}

struct Revocation: Equatable {
    let id: String
    /// A version or "*".
    let version: String
    let reason: String

    func matches(_ id: String, _ version: SemVer) -> Bool { self.id == id && (self.version == "*" || self.version == version.description) }
}

struct RegistryIndex: Equatable {
    let channel: String
    let sequence: Int
    let expires: Date
    let plugins: [String: [RegistryEntry]]
    let revoked: [Revocation]

    init(_ j: JSON) throws {
        guard j["format"]?.int == 1, let ch = j["channel"]?.string, let seq = j["sequence"]?.int,
              let exp = j["expires"]?.string.flatMap({ ISO8601DateFormatter().date(from: $0) }) else {
            throw RegistryError.malformed
        }
        channel = ch
        sequence = seq
        expires = exp
        var p: [String: [RegistryEntry]] = [:]
        for (id, v) in j["plugins"]?.object ?? [:] {
            p[id] = (v["versions"]?.array ?? []).compactMap(RegistryEntry.init).filter { $0.id == id }.sorted { $0.version < $1.version }
        }
        plugins = p
        revoked = (j["revoked"]?.array ?? []).compactMap { r in
            guard let id = r["id"]?.string, let v = r["version"]?.string else { return nil }
            return Revocation(id: id, version: v, reason: PluginText.sanitize(r["reason"]?.string ?? "", max: 200, keepNewlines: false))
        }
    }

    func entries(forCardType type: String) -> [RegistryEntry] {
        plugins.values.flatMap { $0 }.filter { $0.cardTypes.contains(type) }
    }
}

enum RegistryError: Error, Equatable {
    case malformed, badSignature, unknownKid, expired, rollback, wrongChannel, unreachable, tooLarge
}

/// Index checks (pure; `RegistryClient` and the tests use it).
enum RegistryVerifier {
    static func verifyIndex(_ bytes: Data, sig sigBytes: Data, channel: RegistryChannel, now: Date, minSequence: Int?,
                            keys: [String: Curve25519SigningKey]? = nil) throws -> RegistryIndex {
        guard let sig = try? JSON.from(data: sigBytes), let kid = sig["kid"]?.string, let s = sig["sig"]?.string else {
            throw RegistryError.malformed
        }
        guard let key = (keys ?? TrustedKeys.keys(for: channel))[kid] else { throw RegistryError.unknownKid }
        guard PluginSignature.verify(bytes, signature: s, key: key) else { throw RegistryError.badSignature }
        guard let j = try? JSON.from(data: bytes) else { throw RegistryError.malformed }
        let index = try RegistryIndex(j)
        guard index.channel == channel.rawValue else { throw RegistryError.wrongChannel }
        if index.expires <= now { throw RegistryError.expired }
        if let minSequence, index.sequence < minSequence { throw RegistryError.rollback }
        return index
    }
}

typealias Curve25519SigningKey = Curve25519.Signing.PublicKey
