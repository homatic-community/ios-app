import Foundation

/// `useStorage`: a plugin's small key/value data, per HA server, capped by the manifest (`permissions.storage`).
/// Lives in Application Support (backed up, unlike the bundles, which can be downloaded again).
@MainActor
final class PluginStorage {
    private let file: URL
    let cap: Int
    private(set) var data: [String: JSON]

    init(directory: URL, cap: Int) {
        file = directory.appendingPathComponent("storage.json")
        self.cap = cap
        data = (try? JSON.from(data: Data(contentsOf: file)))?.object ?? [:]
    }

    /// `value` null deletes. Throws `.limit` when the result would exceed the cap.
    func set(_ key: String, _ value: JSON) throws {
        guard !key.isEmpty, key.count <= 128 else { throw PluginError.invalid("key") }
        var next = data
        if value.isNull { next[key] = nil } else { next[key] = value }
        let bytes = try JSON.object(next).data()
        guard bytes.count <= cap else { throw PluginError.limit("storage over \(cap) bytes") }
        data = next
        try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clear() {
        data = [:]
        try? FileManager.default.removeItem(at: file)
    }
}
