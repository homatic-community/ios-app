import Foundation

/// Cached first paint: the last rendered tree (and height) of one card, shown at once on the next mount and
/// replaced by the live tree. It holds entity states, so: Caches, protected until first unlock, keyed by
/// HA server + plugin + version + config, wiped on logout / server switch / plugin removal.
@MainActor
final class PluginTreeCache {
    private let file: URL
    private(set) var tree: JSON?
    private(set) var height: CGFloat?

    init(directory: URL, pluginID: String, version: SemVer, config: JSON) {
        let key = PluginSignature.sha256Hex(Data("\(pluginID)@\(version)\n\((try? Canonical.encode(config)) ?? "")".utf8))
        file = directory.appendingPathComponent(pluginID).appendingPathComponent("\(key.prefix(32)).json")
        if let j = try? JSON.from(data: Data(contentsOf: file)) {
            tree = j["tree"]
            height = j["height"]?.double.map { CGFloat($0) }
        }
    }

    func save(tree: JSON, height: CGFloat) {
        self.tree = tree
        self.height = height
        let j: JSON = ["tree": tree, "height": .number(Double(height))]
        guard let d = try? j.data() else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
