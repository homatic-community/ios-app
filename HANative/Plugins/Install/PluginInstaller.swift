import Foundation

/// Download → verify → extract → install, in that order; any failure leaves nothing behind.
///
/// 1. Size-capped download of the entry's artifact (exact size from the signed index).
/// 2. sha256 and Ed25519 signature checked **before** the archive is opened.
/// 3. `TarGzReader` unpacks into memory with path / type / size rules.
/// 4. The manifest must match the index entry (id, version, card types, and permissions exactly – consent
///    integrity) and its `sdk` range must include this app's runtime.
/// 5. Written into a fresh temp dir, then moved atomically to `bundles/<id>/<version>/`.
@MainActor
enum PluginInstaller {
    enum Failure: Error, Equatable {
        case download(String)
        case sizeMismatch
        case shaMismatch
        case badSignature
        case archive(TarGzReader.Failure)
        case manifestMismatch(String)
        case incompatible(String)
        case io(String)
    }

    struct Result {
        let directory: URL
        let bundleSHA256: String
        let manifest: PluginManifest
    }

    static func install(_ entry: RegistryEntry, channel: RegistryChannel, transport: any RegistryTransport,
                        into bundles: URL) async throws -> Result {
        guard entry.size > 0, entry.size <= PrimitiveSchema.bundled.limits.maxPackageBytes else { throw Failure.sizeMismatch }
        let data: Data
        do { data = try await transport.fetch(entry.path, maxBytes: entry.size) }
        catch { throw Failure.download(String(describing: error)) }
        return try verifyAndInstall(data, entry: entry, channel: channel, into: bundles)
    }

    static func verify(_ data: Data, entry: RegistryEntry, channel: RegistryChannel) throws -> [String: Data] {
        guard data.count == entry.size else { throw Failure.sizeMismatch }
        guard PluginSignature.sha256Hex(data) == entry.sha256 else { throw Failure.shaMismatch }
        guard let key = TrustedKeys.keys(for: channel)[entry.kid],
              PluginSignature.verify(PluginSignature.artifactPayload(id: entry.id, version: entry.version.description,
                                                                    sha256: entry.sha256, size: entry.size, kid: entry.kid),
                                     signature: entry.sig, key: key) else { throw Failure.badSignature }
        let files: [String: Data]
        do { files = try TarGzReader.read(data) } catch let e as TarGzReader.Failure { throw Failure.archive(e) }
        guard let mData = files["manifest.json"], let mj = try? JSON.from(data: mData), let m = try? PluginManifest(mj) else {
            throw Failure.manifestMismatch("manifest unreadable")
        }
        guard m.id == entry.id, SemVer(m.version) == entry.version else { throw Failure.manifestMismatch("id/version") }
        guard Set(m.cardTypes) == Set(entry.cardTypes), Set(m.rowTypes) == Set(entry.rowTypes),
              Set(m.featureTypes) == Set(entry.featureTypes) else { throw Failure.manifestMismatch("card types") }
        guard m.permissions == entry.permissions else { throw Failure.manifestMismatch("permissions differ from the index") }
        guard PluginHost.runtimeVersion.satisfies(m.sdk), m.sdk == entry.sdk else { throw Failure.incompatible(m.sdk) }
        guard (files["plugin.bundle.js"]?.count ?? 0) <= PrimitiveSchema.bundled.limits.maxBundleBytes else { throw Failure.archive(.tooLarge) }
        return files
    }

    static func verifyAndInstall(_ data: Data, entry: RegistryEntry, channel: RegistryChannel, into bundles: URL) throws -> Result {
        let files = try verify(data, entry: entry, channel: channel)
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("plugin-install-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: tmp) }
            for (name, d) in files {
                let url = tmp.appendingPathComponent(name)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try d.write(to: url, options: .withoutOverwriting)
            }
            let dest = bundles.appendingPathComponent(entry.id).appendingPathComponent(entry.version.description)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: tmp, to: dest)
            var excluded = bundles
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            try? excluded.setResourceValues(rv)
            let m = try PluginManifest(JSON.from(data: files["manifest.json"]!))
            return Result(directory: dest, bundleSHA256: PluginSignature.sha256Hex(files["plugin.bundle.js"]!), manifest: m)
        } catch let e as Failure {
            throw e
        } catch {
            throw Failure.io(error.localizedDescription)
        }
    }
}
