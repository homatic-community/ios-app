import Foundation
import Testing
@testable import HANative

@MainActor
@Suite struct OnboardingTests {
    private func defaults() -> UserDefaults {
        let name = "onboarding-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func migrationMarksSignedInUsersDone() {
        let d = defaults()
        Onboarding.migrate(d, signedIn: true)
        #expect(d.bool(forKey: Onboarding.doneKey))
    }

    @Test func migrationLeavesNewUsersToOnboard() {
        let d = defaults()
        Onboarding.migrate(d, signedIn: false)
        #expect(d.object(forKey: Onboarding.doneKey) != nil)
        #expect(!d.bool(forKey: Onboarding.doneKey))
    }

    @Test func migrationRunsOnce() {
        let d = defaults()
        d.set(false, forKey: Onboarding.doneKey) // signed out after onboarding
        Onboarding.migrate(d, signedIn: true)
        #expect(!d.bool(forKey: Onboarding.doneKey))
    }

    @Test func stepsWithAndWithoutMusic() {
        #expect(Onboarding.steps(hasMusic: false) == [.server, .wifi, .push, .dashboards])
        #expect(Onboarding.steps(hasMusic: true) == [.server, .wifi, .push, .music, .dashboards])
        #expect(Onboarding.steps(hasMusic: true, viaVPN: true) == [.server, .push, .music, .dashboards])
    }

    @Test func ssidsAreTrimmedAndNotDuplicated() {
        #expect(Onboarding.adding("Otthon", to: []) == ["Otthon"])
        #expect(Onboarding.adding(" Otthon ", to: ["Otthon"]) == ["Otthon"])
        #expect(Onboarding.adding("  ", to: ["Otthon"]) == ["Otthon"])
        #expect(Onboarding.adding("Garázs", to: ["Otthon"]) == ["Otthon", "Garázs"])
    }
}

@MainActor
@Suite struct DashboardCompatibilityTests {
    @Test func countsLeafCardsInsideContainers() {
        let config: JSON = ["views": [
            ["cards": [
                ["type": "tile"],
                ["type": "vertical-stack", "cards": [
                    ["type": "entities"],
                    ["type": "horizontal-stack", "cards": [["type": "custom:foo-card"], ["type": "gauge"]]],
                ]],
                ["type": "conditional", "card": ["type": "custom:foo-card"]],
                ["type": "custom:layout-card", "cards": [["type": "grid", "cards": [["type": "button"]]]]],
            ]],
        ]]
        let r = DashboardCompatibility.report(config: config)
        #expect(r.total == 6)
        #expect(r.unsupported == ["custom:foo-card": 2])
        #expect(r.supported == 4)
        #expect(r.percent == 66)
        #expect(r.unsupportedText == "foo-card ×2")
    }

    @Test func sectionsHeadersAndPopups() {
        let config: JSON = ["views": [
            ["type": "sections", "header": ["card": ["type": "markdown"]], "sections": [
                ["cards": [["type": "heading"], ["type": "custom:bubble-card", "card_type": "pop-up"], ["type": "custom:bubble-card"]]],
                ["cards": [["type": "custom:bar-card"], ["type": "custom:aaa-card"]]],
            ]],
        ]]
        let r = DashboardCompatibility.report(config: config)
        #expect(r.total == 5)
        #expect(r.unsupported == ["custom:bar-card": 1, "custom:aaa-card": 1])
        #expect(r.unsupportedText == "aaa-card, bar-card")
    }

    @Test func emptyAndFullDashboards() {
        #expect(DashboardCompatibility.report(config: ["strategy": ["type": "original-states"]]) == .init())
        #expect(DashboardCompatibility.Report().percent == 100)
        #expect(DashboardCompatibility.Report(total: 44, unsupported: ["x": 2]).percent == 95)
        #expect(DashboardCompatibility.Report(total: 200, unsupported: ["x": 1]).percent == 99)
    }

    @Test func everyNativeTypeIsSupported() {
        for t in CardSupport.nativeTypes where !["vertical-stack", "horizontal-stack", "masonry", "grid", "conditional",
                                                  "custom:layout-card"].contains(t) {
            let r = DashboardCompatibility.report(config: ["views": [["cards": [["type": .string(t)]]]]])
            #expect(r.unsupported.isEmpty, "\(t)")
        }
    }
}
