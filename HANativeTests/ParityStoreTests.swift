import Foundation
import Testing
@testable import HANative

/// `fixtures/parity/store.json` + `route.json`: the Swift side of the shared vectors (the Android `ParityStoreTest` /
/// `ParityRouteTest` run the same files, see `fixtures/parity/README.md`).
/// Needs `HAStore.applyEntityEvent` to be internal (it was `private`).
@MainActor
@Suite(.serialized) struct ParityStoreTests {
    @Test func entityEvents() throws {
        let v = try ParityVectors.load("store")
        #expect(!v.cases.isEmpty)
        for c in v.cases {
            let store = HAStore(mock: MockBackend())
            for ev in c.input["events"]?.array ?? [] { store.applyEntityEvent(ev) }
            if let ids = c.expected["entityIDs"]?.array {
                #expect(store.entityIDs == ids.compactMap(\.string), "\(c.name): entityIDs")
            }
            for (id, want) in c.expected["entities"]?.object ?? [:] {
                let e = store.entity(id)
                if let x = want["exists"]?.bool { #expect(e.exists == x, "\(c.name): \(id) exists") }
                if let x = want["state"]?.string { #expect(e.state == x, "\(c.name): \(id) state") }
                if let a = want["attributes"] {
                    #expect(ParityVectors.equal(a, .object(e.attributes), tolerance: c.tolerance), "\(c.name): \(id) attributes")
                }
                if let x = want["lc"]?.double {
                    #expect(abs(e.lastChanged.timeIntervalSince1970 - x) <= c.tolerance, "\(c.name): \(id) lc")
                }
                if let x = want["lu"]?.double {
                    #expect(abs(e.lastUpdated.timeIntervalSince1970 - x) <= c.tolerance, "\(c.name): \(id) lu")
                }
            }
        }
    }
}

@MainActor
@Suite(.serialized) struct ParityRouteTests {
    /// The raw `cases` of route.json: `ParityVectors.Case` doesn't carry the per-case `platforms` key.
    private static func platforms() throws -> [[String]?] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/parity/route.json")
        let root = try JSON.from(data: Data(contentsOf: url))
        return (root["cases"]?.array ?? []).map { $0["platforms"]?.array?.compactMap(\.string) }
    }

    /// iOS can't build an `NWPath` or stub the probe: those cases say `platforms: ["android"]` and are skipped here.
    /// The rest use a local address nothing listens on (127.0.0.1:9), so the real probe answers "not HA".
    @Test func routeDecision() async throws {
        let saved = HARoute.currentSSID
        defer { HARoute.currentSSID = saved }
        let v = try ParityVectors.load("route")
        let platforms = try Self.platforms()
        #expect(platforms.count == v.cases.count)
        var ran = 0
        for (c, only) in zip(v.cases, platforms) {
            if let only, !only.contains("ios") { continue }
            let i = c.input
            let creds = Credentials(
                localURL: i["local"]?.string.flatMap { URL(string: $0) },
                remoteURL: i["remote"]?.string.flatMap { URL(string: $0) },
                homeSSIDs: (i["homeSSIDs"]?.array ?? []).compactMap(\.string),
                viaVPN: i["vpn"]?.bool ?? false,
                auth: .longLived("t"))
            if let name = i["ssid"]?.string { HARoute.currentSSID = { name } } else { HARoute.currentSSID = nil }
            let failedAt = i["localFailedAgoMs"]?.double.map { Date().addingTimeInterval(-$0 / 1000) }
            let got = await HARoute.pick(creds, path: nil, localFailedAt: failedAt)
            if c.expected.isNull {
                #expect(got == nil, "\(c.name)")
            } else {
                #expect(got?.0.absoluteString == c.expected["url"]?.string, "\(c.name): url")
                #expect(got?.1 == (c.expected["route"]?.string == "local" ? HARoute.local : HARoute.remote), "\(c.name): route")
            }
            ran += 1
        }
        #expect(ran > 0)
    }
}
