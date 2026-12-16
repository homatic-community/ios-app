import Foundation
import Observation

/// The signed plugin index for one channel: fetch, verify, cache, and the device's memory of what it has seen.
///
/// - Rejects an index with a bad signature, an unknown kid, another channel's data, or a `sequence` lower than the
///   highest one seen (rollback). An expired index still feeds revocations but allows no installs or updates.
/// - Keeps the last good index; refreshes at most every 6 h (or on demand).
/// - Revocations, once seen, are kept forever, even if a later index is older or missing.
@Observable
@MainActor
final class RegistryClient {
    enum Status: Equatable {
        case never
        case fresh
        /// Expired or unreachable: installed plugins keep running, nothing new installs.
        case stale(String)
    }

    let channel: RegistryChannel
    private(set) var index: RegistryIndex?
    private(set) var status: Status = .never
    private(set) var lastRefresh: Date?
    /// "id@version" → reason.
    private(set) var revocations: [String: String] = [:]
    @ObservationIgnored let transport: any RegistryTransport
    @ObservationIgnored private let directory: URL
    @ObservationIgnored var now: () -> Date = { Date() }
    static let refreshInterval: TimeInterval = 6 * 3600
    static let maxIndexBytes = 1 << 20

    init(channel: RegistryChannel, transport: any RegistryTransport, directory: URL) {
        self.channel = channel
        self.transport = transport
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        loadState()
        loadCached()
    }

    var canInstall: Bool { status == .fresh && index != nil }
    private var highestSequence: Int { (try? JSON.from(data: Data(contentsOf: stateFile)))?["sequence"]?.int ?? 0 }
    private var stateFile: URL { directory.appendingPathComponent("state.json") }
    private var cacheFile: URL { directory.appendingPathComponent("index.json") }
    private var cacheSigFile: URL { directory.appendingPathComponent("index.json.sig") }

    func refreshIfNeeded() async {
        if let last = lastRefresh, now().timeIntervalSince(last) < Self.refreshInterval, status == .fresh { return }
        await refresh()
    }

    func refresh() async {
        lastRefresh = now()
        do {
            async let b = transport.fetch("index.json", maxBytes: Self.maxIndexBytes)
            async let s = transport.fetch("index.json.sig", maxBytes: 4096)
            let (bytes, sig) = try await (b, s)
            let index = try RegistryVerifier.verifyIndex(bytes, sig: sig, channel: channel, now: now(), minSequence: highestSequence)
            accept(index)
            try? bytes.write(to: cacheFile, options: .atomic)
            try? sig.write(to: cacheSigFile, options: .atomic)
            saveState(sequence: index.sequence)
            status = .fresh
        } catch RegistryError.expired {
            // Validly signed but expired: still a source of revocations, never of installs.
            if let bytes = try? await transport.fetch("index.json", maxBytes: Self.maxIndexBytes),
               let sig = try? await transport.fetch("index.json.sig", maxBytes: 4096),
               let idx = try? RegistryVerifier.verifyIndex(bytes, sig: sig, channel: channel, now: .distantPast, minSequence: highestSequence) {
                accept(idx)
            }
            status = .stale("expired")
        } catch let e as RegistryError {
            PluginRuntime.log.error("registry \(self.channel.rawValue, privacy: .public): \(String(describing: e), privacy: .public)")
            markStale(e)
        } catch {
            markStale(.unreachable)
        }
    }

    private func markStale(_ e: RegistryError) {
        if let idx = index, idx.expires <= now() { status = .stale("expired") }
        else { status = .stale(e == .unreachable ? "unreachable" : "rejected") }
    }

    private func loadCached() {
        guard let bytes = try? Data(contentsOf: cacheFile), let sig = try? Data(contentsOf: cacheSigFile),
              let idx = try? RegistryVerifier.verifyIndex(bytes, sig: sig, channel: channel, now: .distantPast, minSequence: nil) else { return }
        accept(idx)
        status = idx.expires > now() ? .fresh : .stale("expired")
    }

    private func accept(_ idx: RegistryIndex) {
        index = idx
        var changed = false
        for r in idx.revoked where revocations["\(r.id)@\(r.version)"] == nil {
            revocations["\(r.id)@\(r.version)"] = r.reason
            changed = true
        }
        if changed { saveState(sequence: max(highestSequence, idx.sequence)) }
    }

    private func loadState() {
        guard let j = try? JSON.from(data: Data(contentsOf: stateFile)) else { return }
        for (k, v) in j["revocations"]?.object ?? [:] { revocations[k] = v.string ?? "" }
    }

    private func saveState(sequence: Int) {
        let j: JSON = ["sequence": .number(Double(max(sequence, highestSequence))),
                       "revocations": .object(revocations.mapValues { .string($0) })]
        try? j.data().write(to: stateFile, options: .atomic)
    }

    /// Why `id@version` was revoked, if it was (remembered even when the index no longer says so).
    func revocation(_ id: String, _ version: SemVer) -> String? {
        revocations["\(id)@\(version)"] ?? revocations["\(id)@*"]
    }

    /// The version to install or update to: the highest one that isn't revoked and fits the runtime. Never lower
    /// than `installed`, unless `installed` is revoked.
    func best(_ id: String, runtime: SemVer = PluginHost.runtimeVersion, installed: SemVer? = nil) -> RegistryEntry? {
        let candidates = (index?.plugins[id] ?? []).filter { e in
            revocation(e.id, e.version) == nil && runtime.satisfies(e.sdk)
        }
        let top = candidates.max { $0.version < $1.version }
        if let installed, let top, top.version < installed, revocation(id, installed) == nil { return nil }
        return top
    }

    /// Plugins (best entry each) rendering `type`.
    func offers(cardType type: String) -> [RegistryEntry] {
        let ids = Set(index?.entries(forCardType: type).map(\.id) ?? [])
        return ids.sorted().compactMap { best($0) }
    }

    func isIncompatible(cardType type: String) -> Bool {
        let all = index?.entries(forCardType: type) ?? []
        return !all.isEmpty && offers(cardType: type).isEmpty && all.contains { revocation($0.id, $0.version) == nil }
    }
}
