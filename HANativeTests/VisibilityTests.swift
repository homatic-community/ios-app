import Foundation
import Testing
@testable import HANative

@MainActor
@Suite struct VisibilityTests {
    let store: HAStore

    init() {
        store = HAStore(mock: MockBackend())
        store.entity("light.l").state = "on"
        store.entity("sensor.t").state = "21.5"
        store.entity("person.p").state = "home"
    }

    func check(_ c: JSON, width: CGFloat = 400) -> Bool { Visibility.check(c, store: store, width: width) }

    @Test func stateConditions() {
        #expect(check(["condition": "state", "entity": "light.l", "state": "on"]))
        #expect(!check(["condition": "state", "entity": "light.l", "state": "off"]))
        #expect(check(["condition": "state", "entity": "light.l", "state": ["off", "on"]]))
        #expect(check(["condition": "state", "entity": "light.l", "state_not": "off"]))
        #expect(!check(["condition": "state", "entity": "light.l", "state_not": ["on", "unavailable"]]))
        #expect(check(["entity": "person.p", "state": "home"])) // legacy: no `condition`
        #expect(check(["condition": "state", "entity": "light.l"])) // nothing to compare
        #expect(check(["condition": "state"])) // no entity
        #expect(!check(["condition": "state", "entity": "light.missing", "state": "on"]))
    }

    @Test func numericConditions() {
        #expect(check(["condition": "numeric_state", "entity": "sensor.t", "above": 20]))
        #expect(!check(["condition": "numeric_state", "entity": "sensor.t", "above": 21.5])) // strict
        #expect(check(["condition": "numeric_state", "entity": "sensor.t", "above": 20, "below": 22]))
        #expect(!check(["condition": "numeric_state", "entity": "sensor.t", "below": "21"]))
        #expect(!check(["condition": "numeric_state", "entity": "light.l", "above": 0])) // not a number
    }

    /// The home strategy's favourites heading only shows with two columns.
    @Test func viewColumnsConditions() {
        #expect(check(["condition": "view_columns", "max": 1], width: 400))
        #expect(!check(["condition": "view_columns", "min": 2], width: 400))
        #expect(check(["condition": "view_columns", "min": 2], width: 800))
    }

    /// A dashboard load that fails on the connection waits for it instead of showing an error.
    @Test func connectionErrorsAreRetried() {
        #expect(DashboardScreen.isConnectionError(HAError.notConnected))
        #expect(DashboardScreen.isConnectionError(HAError.timeout))
        #expect(DashboardScreen.isConnectionError(URLError(.networkConnectionLost)))
        #expect(DashboardScreen.isConnectionError(NSError(domain: NSPOSIXErrorDomain, code: 53)))
        #expect(!DashboardScreen.isConnectionError(HAError.server("x")))
        #expect(!DashboardScreen.isConnectionError(DashboardStrategy.Unsupported(type: "x")))
    }

    @Test func compositeConditions() {
        let on: JSON = ["condition": "state", "entity": "light.l", "state": "on"]
        let off: JSON = ["condition": "state", "entity": "light.l", "state": "off"]
        #expect(check(["condition": "and", "conditions": [on, on]]))
        #expect(!check(["condition": "and", "conditions": [on, off]]))
        #expect(check(["condition": "or", "conditions": [off, on]]))
        #expect(!check(["condition": "or", "conditions": [off]]))
        #expect(check(["condition": "not", "conditions": [on, off]]))
        #expect(!check(["condition": "not", "conditions": [on]]))
        #expect(check(["condition": "user", "users": ["x"]])) // unsupported: shown
    }

    @Test func screenConditions() {
        #expect(Visibility.mediaQuery("(min-width: 768px)", width: 800))
        #expect(!Visibility.mediaQuery("(min-width: 768px)", width: 400))
        #expect(Visibility.mediaQuery("(min-width: 0px) and (max-width: 767px)", width: 400))
        #expect(!Visibility.mediaQuery("(min-width: 0px) and (max-width: 767px)", width: 1024))
        #expect(Visibility.mediaQuery("", width: 1))
        #expect(check(["condition": "screen", "media_query": "(max-width: 500px)"], width: 390))
    }

    @Test func cardShown() {
        let hidden: JSON = ["condition": "state", "entity": "light.l", "state": "off"]
        #expect(Visibility.isVisible(nil, store: store, width: 400))
        #expect(!Visibility.isShown(["type": "tile", "visibility": [hidden]], store: store, width: 400))
        #expect(Visibility.isShown(["type": "tile"], store: store, width: 400))
        #expect(!Visibility.isShown(["type": "conditional", "conditions": [hidden]], store: store, width: 400))
        // only conditional cards use `conditions`
        #expect(Visibility.isShown(["type": "tile", "conditions": [hidden]], store: store, width: 400))
    }
}
