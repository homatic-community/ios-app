import Foundation
import Testing
@testable import HANative

/// The default dashboard nobody took control of has no stored config (`config_not_found`): it comes back as the
/// frontend's `original-states` strategy and is generated like the frontend does (`fixtures/parity/strategy.json`,
/// shared with the Android `ParityStrategyTest`).
@MainActor
struct DefaultDashboardTests {
    @Test func parityVectors() throws {
        let v = try ParityVectors.load("strategy")
        #expect(!v.cases.isEmpty)
        for c in v.cases {
            let actual: JSON
            switch c.fn {
            case "generate": actual = DefaultDashboard.generate(c.input)
            case "areas": actual = AreaStrategies.areas(c.input)
            case "home": actual = AreaStrategies.home(c.input)
            case "compare":
                actual = .number(Double(DefaultDashboard.compare(c.input["a"]?.string ?? "", c.input["b"]?.string ?? "")))
            default: Issue.record("unknown fn \(c.fn)"); continue
            }
            #expect(ParityVectors.equal(actual, c.expected, tolerance: c.tolerance), "\(c.name) [\(c.fn)]: got \(actual)")
        }
    }

    @Test func missingConfigIsGenerated() async throws {
        let mock = MockBackend(states: ["light.nappali": ["s": "on", "a": ["friendly_name": "Nappali"]],
                                        "light.kert": ["s": "off", "a": ["friendly_name": "Kert"]]],
                               registry: [["ei": "light.nappali", "ai": "nappali"]],
                               areas: [["area_id": "nappali", "name": "Nappali"]])
        let store = await connectedStore(mock)
        let raw = try await store.dashboardConfig(nil)
        #expect(raw["strategy"]?["type"]?.string == "original-states")
        let cards = try await DashboardStrategy.resolve(raw, store: store)["views"]?[0]?["cards"]?.array ?? []
        #expect(cards.first == ["type": "entities", "entities": ["light.nappali"], "title": "Nappali"])
        // The mock's titles (`frontend/get_translations`) name the domain section.
        #expect(cards.contains(["type": "entities", "entities": ["light.kert"], "title": "Light"]))
        // Its energy prefs have a grid source.
        #expect(cards.contains { $0["type"]?.string == "energy-distribution" })
    }

    /// Tab bar settings / onboarding: the generated cards count, not "No cards".
    @Test func compatibilityCountsTheGeneratedCards() async throws {
        let mock = MockBackend(states: ["light.nappali": ["s": "on", "a": ["friendly_name": "Nappali"]]])
        let store = await connectedStore(mock)
        let reports = await DashboardCompatibility.load(store)
        let id = try #require(store.dashboards.first { $0.urlPath == nil }?.id)
        #expect((reports[id]?.total ?? 0) > 0)
    }

    /// The `areas` / `home` strategies come back generated: an overview, then the areas as subviews.
    @Test func areaStrategiesAreGenerated() async throws {
        let mock = MockBackend(states: ["light.nappali": ["s": "on", "a": ["friendly_name": "Nappali", "supported_color_modes": ["onoff"]]]],
                               registry: [["ei": "light.nappali", "ai": "nappali"]],
                               areas: [["area_id": "nappali", "name": "Nappali"]])
        let store = await connectedStore(mock)
        for type in ["areas", "home"] {
            let views = try await DashboardStrategy.resolve(["strategy": ["type": .string(type)]], store: store)["views"]?.array ?? []
            #expect(views.first?["subview"] == nil, "\(type)")
            let area = try #require(views.first { $0["path"]?.string == "areas-nappali" }, "\(type)")
            #expect(area["subview"]?.bool == true)
            #expect(area["title"]?.string == "Nappali")
            let tiles = (area["sections"]?.array ?? []).flatMap { $0["cards"]?.array ?? [] }.filter { $0["type"]?.string == "tile" }
            #expect(tiles.contains { $0["entity"]?.string == "light.nappali" }, "\(type)")
        }
    }

    @Test func storedConfigIsUntouched() async throws {
        let config: JSON = ["views": [["title": "Otthon", "cards": []]]]
        let store = await connectedStore(MockBackend(dashboards: ["lovelace": config]))
        #expect(try await store.dashboardConfig(nil) == config)
        #expect(try await DashboardStrategy.resolve(config, store: store) == config)
    }

    /// Generated people grids: a person without a picture shows initials.
    @Test func personInitials() {
        #expect(PictureEntityCard.initials("Kovács István") == "KI")
        #expect(PictureEntityCard.initials("lilla") == "L")
        #expect(PictureEntityCard.initials("Anna Mária Béla") == "AM")
    }

    @Test func otherServerErrorsStayErrors() {
        #expect(Telemetry.kind(HAError.configNotFound) == "configNotFound")
        #expect(HAError.server("boom").errorDescription == "boom")
    }
}
