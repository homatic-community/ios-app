import CryptoKit
import Foundation
import Testing
@testable import HANative

/// The signed byte format and the registry/archive rules, checked against homatic-plugins' test vectors
/// (`fixtures/plugins`, synced by scripts/sync-plugin-fixtures.mjs).
@MainActor
@Suite struct PluginRegistryTests {
    let vectors = MockBackend.fixturesDirectory.appendingPathComponent("plugins")
    let now = ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")!

    func json(_ path: String) throws -> JSON { try JSON.from(data: Data(contentsOf: vectors.appendingPathComponent(path))) }
    func data(_ path: String) throws -> Data { try Data(contentsOf: vectors.appendingPathComponent(path)) }

    @Test func canonicalJSONMatchesNode() throws {
        for c in try json("signatures.json")["canonical"]?.array ?? [] {
            #expect(try Canonical.encode(c["value"]!) == c["canonical"]?.string)
        }
        #expect(throws: Canonical.NotCanonicalizable.self) { try Canonical.encode(["a": 1.5]) }
    }

    @Test func signatureVectors() throws {
        let keys = TrustedKeys.keys(for: .test)
        let sigs = try json("signatures.json")["signatures"]?.array ?? []
        #expect(sigs.count == 4)
        for s in sigs {
            let p = s["payload"]!
            let payload = PluginSignature.artifactPayload(id: p["id"]!.string!, version: p["version"]!.string!, sha256: p["sha256"]!.string!,
                                                          size: p["size"]!.int!, kid: p["kid"]!.string!)
            #expect(String(decoding: payload, as: UTF8.self) == s["canonical"]?.string)
            let ok = keys[s["kid"]!.string!].map { PluginSignature.verify(payload, signature: s["signature"]!.string!, key: $0) } ?? false
            #expect(ok == s["valid"]?.bool, "\(s["name"]?.string ?? "")")
        }
    }

    @Test func indexScenarios() throws {
        func verify(_ dir: String, min: Int? = nil) throws -> RegistryIndex {
            try RegistryVerifier.verifyIndex(data("registry/\(dir)/index.json"), sig: data("registry/\(dir)/index.json.sig"),
                                             channel: .test, now: now, minSequence: min)
        }
        #expect(try verify("v1").sequence == 2)
        #expect(try verify("update").plugins["hello"]?.map(\.version.description) == ["1.0.0", "1.1.0"])
        #expect(try verify("revoked").revoked.map(\.version) == ["1.0.0", "1.1.0"])
        #expect(throws: RegistryError.rollback) { try verify("rollback", min: 2) }
        #expect(throws: RegistryError.expired) { try verify("expired") }
        #expect(throws: RegistryError.unknownKid) { try verify("unknown-kid") }
        #expect(throws: RegistryError.badSignature) { try verify("bad-signature") }
        // a key verifies only its own channel
        #expect(throws: RegistryError.unknownKid) {
            try RegistryVerifier.verifyIndex(data("registry/v1/index.json"), sig: data("registry/v1/index.json.sig"), channel: .prod, now: now, minSequence: nil)
        }
    }

    @Test func artifactChecks() throws {
        let idx = try RegistryVerifier.verifyIndex(data("registry/v1/index.json"), sig: data("registry/v1/index.json.sig"), channel: .test, now: now, minSequence: nil)
        let e = idx.plugins["hello"]![0]
        let files = try PluginInstaller.verify(data("registry/v1/" + e.path), entry: e, channel: .test)
        #expect(files.keys.sorted() == ["manifest.json", "plugin.bundle.js"])
        #expect(throws: PluginInstaller.Failure.shaMismatch) { try PluginInstaller.verify(data("registry/tampered-artifact/" + e.path), entry: e, channel: .test) }
        #expect(throws: PluginInstaller.Failure.sizeMismatch) { try PluginInstaller.verify(data("registry/update/plugins/hello/1.1.0/plugin.tgz"), entry: e, channel: .test) }
    }

    @Test func archiveVectors() throws {
        for c in try json("archives/cases.json")["cases"]?.array ?? [] {
            let file = c["file"]!.string!, expect = c["expect"]!.string!
            let d = try data("archives/\(file)")
            do {
                _ = try TarGzReader.read(d)
                #expect(expect == "ok", "\(file) was accepted")
            } catch let e as TarGzReader.Failure {
                #expect(e.rawValue == expect, "\(file): \(e)")
            }
        }
    }

    @Test func releaseBuildsTrustOnlyProdKeys() {
        #expect(TrustedKeys.prod.allSatisfy { $0.channel == .prod && $0.kid.hasPrefix("prod-") })
        // the prod channel never accepts staging / test keys, even in a DEBUG build
        #expect(Set(TrustedKeys.keys(for: .prod).keys) == Set(TrustedKeys.prod.map(\.kid)))
        #expect(TrustedKeys.keys(for: .prod)["test-d42ad4fd441d"] == nil)
        #expect(!IntegrationProfiles.hello.debugOnly && IntegrationProfiles.all["homatic_hello"] != nil)
    }
}

/// Install, update, consent and revocation against the mock registry.
@MainActor
@Suite(.serialized) struct PluginInstallTests {
    func store(_ scenario: String, states: [String: JSON] = [:]) async -> (MockBackend, HAStore) {
        let mock = MockBackend(states: states)
        mock.pluginRegistry = MockBackend.pluginRegistry(scenario)
        let s = await connectedStore(mock)
        s.plugins.registry.now = { ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")! }
        return (mock, s)
    }

    @Test func installsFromTheSignedRegistry() async throws {
        let (_, s) = await store("v1")
        await s.plugins.refresh()
        #expect(s.plugins.registry.status == .fresh)
        guard case .available(let e) = s.plugins.status(forCardType: "custom:homatic-hello-card") else { Issue.record("not offered"); return }
        try await s.plugins.install(e, silent: false)
        guard case .installed(let p) = s.plugins.status(forCardType: "custom:homatic-hello-card") else { Issue.record("not installed"); return }
        #expect(p.version.description == "1.0.0")
        #expect(p.granted == e.permissions)
        #expect(p.profileVersions == ["homatic_hello": 1])
    }

    @Test func tamperedArtifactIsRefused() async {
        let (_, s) = await store("tampered-artifact")
        await s.plugins.refresh()
        guard case .available(let e) = s.plugins.status(forCardType: "custom:homatic-hello-card") else { Issue.record("not offered"); return }
        await #expect(throws: PluginInstaller.Failure.shaMismatch) { try await s.plugins.install(e, silent: false) }
        #expect(s.plugins.installed.isEmpty)
    }

    @Test func expandedUpdateWaitsForConsentAndRevocationDisables() async throws {
        let (mock, s) = await store("v1")
        await s.plugins.preinstall(["hello"])
        #expect(s.plugins.installed["hello"]?.version.description == "1.0.0")
        // 1.1.0 adds light.turn_off: it waits, 1.0.0 keeps running
        mock.pluginRegistry = MockBackend.pluginRegistry("update")
        await s.plugins.refresh(force: true)
        #expect(s.plugins.installed["hello"]?.version.description == "1.0.0")
        #expect(s.plugins.pendingUpdates["hello"]?.version.description == "1.1.0")
        s.plugins.detect(config: ["views": [["cards": [["type": "custom:homatic-hello-card", "light": "light.a"]]]]])
        #expect(s.plugins.consent?.kind == .update(from: SemVer("1.0.0")!))
        await s.plugins.accept(s.plugins.consent!)
        #expect(s.plugins.installed["hello"]?.version.description == "1.1.0")
        #expect(s.plugins.installed["hello"]?.granted["services"] == ["light.toggle", "light.turn_off"])
        // revoked: off at once, with the reason, and remembered even if the index goes back
        mock.pluginRegistry = MockBackend.pluginRegistry("revoked")
        await s.plugins.refresh(force: true)
        guard case .blocked(_, let reason) = s.plugins.status(forCardType: "custom:homatic-hello-card") else { Issue.record("still running"); return }
        #expect(reason.contains("Test revocation"))
        mock.pluginRegistry = MockBackend.pluginRegistry("update")
        await s.plugins.refresh(force: true)
        #expect(s.plugins.registry.status == .stale("rejected")) // sequence 3 < 4: rollback
        #expect(s.plugins.registry.revocation("hello", SemVer("1.1.0")!) != nil)
    }

    @Test func silentUpdateWithinGrantedPermissions() async throws {
        let (mock, s) = await store("v1")
        await s.plugins.preinstall(["hello"])
        // pretend the user once granted more than 1.1.0 needs
        var p = s.plugins.installed["hello"]!
        p.granted = ["entities": ["fromConfig": true, "configKeys": ["sensor", "light"]], "services": ["light.toggle", "light.turn_off"],
                     "storage": 4096, "integrations": ["homatic_hello"]]
        s.plugins.setInstalledForTests(p)
        mock.pluginRegistry = MockBackend.pluginRegistry("update")
        await s.plugins.refresh(force: true)
        #expect(s.plugins.installed["hello"]?.version.description == "1.1.0")
        #expect(s.plugins.pendingUpdates.isEmpty)
    }

    @Test func skipIsRememberedPerVersion() async {
        let (_, s) = await store("v1")
        await s.plugins.refresh()
        let dash: JSON = ["views": [["cards": [["type": "custom:homatic-hello-card", "light": "light.a"]]]]]
        s.plugins.detect(config: dash)
        #expect(s.plugins.consent?.entry.key == "hello@1.0.0")
        #expect(s.plugins.consent?.cards.count == 1)
        s.plugins.skip(s.plugins.consent!)
        s.plugins.detect(config: dash)
        #expect(s.plugins.consent == nil)
    }

    @Test func expiredIndexAllowsNoInstalls() async {
        let (_, s) = await store("expired")
        await s.plugins.refresh()
        #expect(s.plugins.registry.status == .stale("expired"))
        #expect(!s.plugins.registry.canInstall)
        #expect(s.plugins.status(forCardType: "custom:homatic-hello-card") == .unsupported)
    }

    @Test func compatibilityStatuses() async {
        let (_, s) = await store("v1")
        await s.plugins.refresh()
        let dash: JSON = ["views": [["cards": [["type": "tile", "entity": "light.a"], ["type": "custom:homatic-hello-card"], ["type": "custom:nope"]]]]]
        var r = DashboardCompatibility.report(config: dash, plugins: s.plugins.status(forCardType:))
        #expect(r.viaPlugin == ["custom:homatic-hello-card": 1])
        #expect(r.unsupported == ["custom:nope": 1])
        #expect(r.percent == 66)
        await s.plugins.preinstall(["hello"])
        r = DashboardCompatibility.report(config: dash, plugins: s.plugins.status(forCardType:))
        #expect(r.plugins == ["custom:homatic-hello-card": 1])
        #expect(r.unsupported == ["custom:nope": 1])
        #expect(r.percent == 66)
    }

    @Test func removeClearsEverything() async {
        let (_, s) = await store("v1")
        await s.plugins.preinstall(["hello"])
        try? s.plugins.session("hello")?.storage.set("x", 1)
        s.plugins.remove("hello")
        #expect(s.plugins.installed.isEmpty)
        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: s.plugins.directory.appendingPathComponent("bundles/hello").path))
        #expect(!fm.fileExists(atPath: s.plugins.directory.appendingPathComponent("storage/hello").path))
    }

    @Test func consentIsPerServer() async {
        let (_, a) = await store("v1")
        let (_, b) = await store("v1")
        await a.plugins.preinstall(["hello"])
        await b.plugins.refresh()
        #expect(a.plugins.installed["hello"] != nil)
        #expect(b.plugins.installed["hello"] == nil)
        #expect(a.plugins.directory != b.plugins.directory)
        #expect(PluginHost.serverKey(Credentials(localURL: URL(string: "http://a.local:8123"), auth: .longLived("x")))
                != PluginHost.serverKey(Credentials(localURL: URL(string: "http://b.local:8123"), auth: .longLived("x"))))
    }
}

/// Sign-out: installed plugins, their state and cached trees go for every server; the public index stays.
@MainActor
@Suite struct PluginWipeTests {
    @Test func wipeAllRemovesEverythingButTheIndex() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("plugin-wipe-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let support = root.appendingPathComponent("support"), caches = root.appendingPathComponent("caches")
        let plugins = support.appendingPathComponent("Plugins")
        let mock = MockBackend(states: [:])
        mock.pluginRegistry = MockBackend.pluginRegistry("v1")
        let s = await connectedStore(mock)
        let host = PluginHost(store: s, serverKey: "server-a", directory: plugins.appendingPathComponent("server-a"),
                              cacheDirectory: caches.appendingPathComponent("PluginTrees").appendingPathComponent("server-a"))
        host.registry.now = { ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")! }
        await host.preinstall(["hello"])
        #expect(host.installed["hello"] != nil)
        _ = host.runForTests(manifest: WipeFixture.manifest, bundle: WipeFixture.bundle)
        #expect(host.session("wipe-test") != nil)
        try fm.createDirectory(at: plugins.appendingPathComponent("registry-prod"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: plugins.appendingPathComponent("registry-prod/index.json"))
        try fm.createDirectory(at: plugins.appendingPathComponent("server-b/storage"), withIntermediateDirectories: true)
        try fm.createDirectory(at: caches.appendingPathComponent("PluginTrees/server-a"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: caches.appendingPathComponent("PluginTrees/server-a/tree.json"))
        #expect(fm.fileExists(atPath: plugins.appendingPathComponent("server-a/installed.json").path))

        host.endAllSessions()
        PluginHost.wipeAll(support: support, caches: caches)

        #expect(host.session("wipe-test") == nil)
        #expect(try fm.contentsOfDirectory(atPath: plugins.path) == ["registry-prod"])
        #expect(fm.fileExists(atPath: plugins.appendingPathComponent("registry-prod/index.json").path))
        #expect(!fm.fileExists(atPath: caches.appendingPathComponent("PluginTrees").path))
    }
}

private enum WipeFixture {
    static let manifest: JSON = [
        "id": "wipe-test", "name": "wipe-test", "version": "1.0.0", "description": "Test plugin", "author": ["name": "Homatic"],
        "license": "MIT", "source": "https://homatic.app", "cardTypes": ["custom:wipe-test-card"], "sdk": "^0.2.0",
        "permissions": ["entities": ["fromConfig": true]],
    ]
    static let bundle = """
        (function () {
          var h = __homatic.modules["react"].createElement;
          __homatic.define(function Card() { return h("Text", null, "hi"); });
        })();
        """
}
