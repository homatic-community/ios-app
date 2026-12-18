import Foundation
import Testing
@testable import HANative

/// The demo data generators must match @homatic/testing's mock (homatic-sdk `test/fixtures/mock-parity.json`), so web
/// stories and the app show the same numbers. The SDK works in UTC; so does this test.
@MainActor
@Suite struct MockParityTests {
    nonisolated static var fixture: JSON? {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("homatic-sdk/test/fixtures/mock-parity.json")
        return (try? Data(contentsOf: url)).flatMap { try? JSON.from(data: $0) }
    }

    nonisolated static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    @Test(.enabled(if: fixture != nil, "homatic-sdk checkout next to ios-app")) func generatorsMatchTheSDK() throws {
        let f = try #require(Self.fixture)
        for s in f["seed"]?.array ?? [] {
            #expect(MockBackend.seed(s["id"]!.string!) == s["value"]!.double!, "seed \(s["id"]!.string!)")
        }
        for s in f["wave"]?.array ?? [] {
            #expect(MockBackend.wave(s["id"]!.string!, base: s["base"]!.double!, at: s["t"]!.double!) == s["value"]!.double!, "wave \(s)")
        }
        for s in f["energyRate"]?.array ?? [] {
            let v = MockBackend.energyRate(s["id"]!.string!, at: s["t"]!.double!, calendar: Self.utc)
            #expect(abs((v ?? .nan) - s["value"]!.double!) < 1e-9, "energyRate \(s)")
        }
        // Hourly solar statistics: each bucket's change is the rounded hourly rate.
        let st = try #require(f["solarStatistics"])
        let start = st["start"]!.double!
        let changes = (0..<24).map { h in ((MockBackend.energyRate(st["id"]!.string!, at: start + Double(h) * 3600, calendar: Self.utc) ?? 0) * 100).rounded() / 100 }
        #expect(changes == (st["change"]?.array ?? []).compactMap(\.double))
    }
}
