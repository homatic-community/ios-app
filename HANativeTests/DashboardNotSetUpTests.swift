import Foundation
import Testing
@testable import HANative

/// The default dashboard nobody took control of has no stored config (`config_not_found`): it comes back as the
/// frontend's `original-states` strategy, which asks the user to take control in Home Assistant.
@MainActor
struct DashboardNotSetUpTests {
    @Test func missingConfigIsOriginalStates() async throws {
        let store = await connectedStore(MockBackend())
        let raw = try await store.dashboardConfig(nil)
        #expect(raw["strategy"]?["type"]?.string == "original-states")
        #expect(throws: DashboardStrategy.NotSetUp.self) { try DashboardStrategy.resolve(raw, store: store) }
        #expect(Telemetry.kind(DashboardStrategy.NotSetUp()) == "dashboardNotSetUp")
    }

    @Test func storedConfigIsUntouched() async throws {
        let config: JSON = ["views": [["title": "Otthon", "cards": []]]]
        let store = await connectedStore(MockBackend(dashboards: ["lovelace": config]))
        #expect(try await store.dashboardConfig(nil) == config)
    }

    @Test func otherServerErrorsStayErrors() {
        #expect(Telemetry.kind(HAError.configNotFound) == "configNotFound")
        #expect(HAError.server("boom").errorDescription == "boom")
    }
}
