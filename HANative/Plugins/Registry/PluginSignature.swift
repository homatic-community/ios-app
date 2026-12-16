import CryptoKit
import Foundation

/// The registry's signed byte format (homatic-plugins/registry/lib.mjs is the reference; test vectors pin it):
/// canonical JSON = keys sorted by UTF-16 code units, no whitespace, strings escaped like `JSON.stringify`,
/// integers only. Artifact signature over canonical `{id, kid, sha256, size, version}`; index signature over the
/// exact bytes of index.json (which is itself canonical).
enum Canonical {
    struct NotCanonicalizable: Error {}

    static func encode(_ j: JSON) throws -> String {
        var out = ""
        try write(j, &out)
        return out
    }

    private static func write(_ j: JSON, _ out: inout String) throws {
        switch j {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n):
            guard n.rounded() == n, abs(n) <= 9_007_199_254_740_991 else { throw NotCanonicalizable() }
            out += String(Int64(n))
        case .string(let s): string(s, &out)
        case .array(let a):
            out += "["
            for (i, v) in a.enumerated() { if i > 0 { out += "," }; try write(v, &out) }
            out += "]"
        case .object(let o):
            out += "{"
            for (i, k) in o.keys.sorted(by: { $0.utf16.lexicographicallyPrecedes($1.utf16) }).enumerated() {
                if i > 0 { out += "," }
                string(k, &out)
                out += ":"
                try write(o[k]!, &out)
            }
            out += "}"
        }
    }

    private static func string(_ s: String, _ out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        out += "\""
    }
}

enum PluginSignature {
    static func artifactPayload(id: String, version: String, sha256: String, size: Int, kid: String) -> Data {
        let j: JSON = ["id": .string(id), "kid": .string(kid), "sha256": .string(sha256), "size": .number(Double(size)),
                       "version": .string(version)]
        return Data(((try? Canonical.encode(j)) ?? "").utf8)
    }

    static func verify(_ data: Data, signature b64: String, key: Curve25519.Signing.PublicKey) -> Bool {
        guard let sig = Data(base64Encoded: b64), sig.count == 64 else { return false }
        return key.isValidSignature(sig, for: data)
    }

    static func sha256Hex(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
}
