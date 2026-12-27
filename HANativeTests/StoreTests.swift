import Foundation
import Testing
@testable import HANative

@MainActor
@Suite struct StoreConnectionTests {
    @Test func connectLoadsStatesRegistryAndDashboards() async {
        let mock = MockBackend(
            states: ["light.l": state("on", ["friendly_name": "Lámpa", "brightness": 200]), "sensor.t": state("21.456")],
            dashboards: ["lovelace": ["views": []], "energia": ["views": []], "rejtett": ["views": []], "zz": ["views": []]],
            sidebar: ["panelOrder": ["zz", "energia", "lovelace"], "hiddenPanels": ["rejtett"]],
            registry: [["ei": "sensor.t", "dp": 1], ["ei": "light.l", "hb": true]])
        let store = await connectedStore(mock)
        #expect(store.epoch == 1)
        #expect(store.entityIDs == ["light.l", "sensor.t"])
        let l = store.entity("light.l")
        #expect(l.exists && l.state == "on" && l.name == "Lámpa" && l.attributes["brightness"] == 200)
        #expect(store.entity("sensor.t").displayPrecision == 1)
        #expect(Format.stateText(store.entity("sensor.t")) == "21,5")
        // sidebar order; hidden last; the default dashboard (not in the list) is added as "_default"
        #expect(store.dashboards.map(\.id) == ["zz", "energia", "_default", "rejtett"])
        #expect(store.dashboards.last?.showInSidebar == false)
    }

    @Test func missingDefaultDashboardIsAdded() async {
        let store = await connectedStore(MockBackend(dashboards: ["a": ["views": []]]))
        #expect(store.dashboards.first?.id == "_default")
        #expect(store.dashboards.first?.title == String(localized: "Overview"))
    }

    @Test func entityModelsAreStableAndPlaceholdersDontExist() async {
        let mock = MockBackend(states: ["light.l": state("off")])
        let store = await connectedStore(mock)
        let before = store.entity("light.l")
        mock.replaceStates(["light.l": state("on", ["brightness": 10]), "switch.new": state("on")])
        #expect(store.entity("light.l") === before) // same object: views keep observing it
        #expect(before.state == "on")
        #expect(store.entityIDs == ["light.l", "switch.new"])
        #expect(store.existingEntity("switch.nope") == nil)
        #expect(store.entity("switch.nope").state == "unavailable") // placeholder
        #expect(store.existingEntity("switch.nope") == nil)
    }

    @Test func removedEntitiesBecomeUnavailable() async {
        let mock = MockBackend(states: ["light.a": state("on"), "light.b": state("on")])
        let store = await connectedStore(mock)
        mock.replaceStates(["light.a": state("on")])
        #expect(store.entity("light.b").state == "unavailable")
        #expect(store.existingEntity("light.b") == nil)
        #expect(store.entityIDs == ["light.a"])
    }

    @Test func attributeDiffsAddAndRemove() async {
        let mock = MockBackend(states: ["light.l": state("on", ["brightness": 200, "color_mode": "hs"])])
        let store = await connectedStore(mock)
        store.callService("light", "turn_off", entityID: "light.l")
        #expect(await waitUntil { store.entity("light.l").state == "off" })
        #expect(store.entity("light.l").attributes["brightness"] == nil) // "-" diff
        #expect(store.entity("light.l").attributes["color_mode"] == "hs")
        // back on at the last brightness (mock behaves like HA)
        store.toggle(store.entity("light.l"))
        #expect(await waitUntil { store.entity("light.l").state == "on" })
        #expect(store.entity("light.l").attributes["brightness"] == 200)
    }

    @Test func personNameByUserID() async {
        let store = await connectedStore(MockBackend(states: [
            "person.anna": state("home", ["friendly_name": "Anna", "user_id": "u1"]), "person.bela": state("home", ["user_id": "u2"]),
        ]))
        #expect(store.personName(userID: "u1") == "Anna")
        #expect(store.personName(userID: "u2") == "person.bela")
        #expect(store.personName(userID: "nobody") == nil)
    }

    @Test func dashboardConfig() async throws {
        let store = await connectedStore(MockBackend(dashboards: ["lovelace": ["title": "Otthon"], "x": ["title": "X"]]))
        #expect(try await store.dashboardConfig(nil)["title"] == "Otthon")
        #expect(try await store.dashboardConfig("x")["title"] == "X")
        #expect(try await store.dashboardConfig("nope")["strategy"]?["type"] == "original-states")
    }
}

@MainActor
@Suite struct StoreActionTests {
    @Test func toggleUsesTheDomainService() async {
        let mock = MockBackend(states: ["lock.z": state("locked"), "cover.c": state("closed"), "scene.s": state("x"),
                                        "input_boolean.b": state("off")])
        let store = await connectedStore(mock)
        for id in ["lock.z", "cover.c", "scene.s", "input_boolean.b"] { store.toggle(store.entity(id)) }
        #expect(await waitUntil { mock.calls.count == 4 })
        #expect(Set(mock.calls) == ["lock.unlock lock.z", "cover.toggle cover.c", "scene.turn_on scene.s",
                                    "input_boolean.toggle input_boolean.b"])
    }

    @Test func serverErrorBecomesASnackbar() async {
        let mock = MockBackend(states: ["light.l": state("off", ["friendly_name": "Nappali"])])
        mock.serviceBehavior = .serverError("Nem sikerült")
        let store = await connectedStore(mock)
        store.toggle(store.entity("light.l"))
        #expect(await waitUntil { store.toast != nil })
        #expect(store.toast?.title == "Nappali")
        #expect(store.toast?.message == "Nem sikerült")
        #expect(store.entity("light.l").state == "off")
    }

    @Test func labelFallsBackToTheService() async {
        let mock = MockBackend()
        mock.serviceBehavior = .serverError("x")
        let store = await connectedStore(mock)
        store.perform("script", "turn_on", data: ["entity_id": "script.missing"])
        #expect(await waitUntil { store.toast != nil })
        #expect(store.toast?.title == "script.turn_on")
    }

    @Test func slowCallShowsASpinnerUntilItEnds() async {
        let mock = MockBackend(states: ["light.l": state("off")])
        mock.serviceBehavior = .delay(ms: 1500)
        let store = await connectedStore(mock)
        store.toggle(store.entity("light.l"), source: "card-1")
        #expect(store.slow.isEmpty) // not yet: under 300 ms
        #expect(await waitUntil { store.slow.contains("card-1") })
        #expect(await waitUntil { store.entity("light.l").state == "on" })
        #expect(await waitUntil { store.slow.isEmpty })
        #expect(store.toast == nil)
    }

    @Test func fastCallNeverSpins() async {
        let mock = MockBackend(states: ["light.l": state("off")])
        let store = await connectedStore(mock)
        store.toggle(store.entity("light.l"))
        #expect(await waitUntil { store.entity("light.l").state == "on" })
        try? await Task.sleep(nanoseconds: 400_000_000)
        #expect(store.slow.isEmpty)
    }

    @Test func overlappingCallsKeepTheSpinnerUntilTheLastEnds() async {
        let mock = MockBackend(states: ["light.l": state("off")])
        mock.serviceBehavior = .delay(ms: 1000)
        let store = await connectedStore(mock)
        store.toggle(store.entity("light.l"), source: "s")
        try? await Task.sleep(nanoseconds: 500_000_000)
        store.toggle(store.entity("light.l"), source: "s")
        #expect(await waitUntil { store.slow.contains("s") })
        #expect(await waitUntil { mock.calls.count == 1 })
        #expect(store.slow.contains("s")) // the second one is still running
        #expect(await waitUntil { mock.calls.count == 2 && store.slow.isEmpty })
    }
}

@MainActor
@Suite struct StoreDataTests {
    @Test func historyParsesMinimalRows() async throws {
        let t0 = pinnedNow.addingTimeInterval(-3600).timeIntervalSince1970
        let mock = MockBackend(states: ["sensor.t": state("20")],
                               history: ["sensor.t": [["s": "19", "lu": .number(t0)], ["s": "20", "lu": .number(t0 + 600)]]])
        let store = await connectedStore(mock)
        let h = try await store.history(entityIDs: ["sensor.t"], hours: 2)
        #expect(h["sensor.t"]?.map(\.1) == ["19", "20"])
        #expect(h["sensor.t"]?.first?.0 == Date(timeIntervalSince1970: t0))
    }

    @Test func statPointAndLogbookParsing() {
        let p = StatPoint(["start": 1_700_000_000_000, "end": 1_700_003_600_000, "mean": 2.5, "change": 1, "junk": "x"])
        #expect(p?.start == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(p?.end == Date(timeIntervalSince1970: 1_700_003_600))
        #expect(p?.mean == 2.5 && p?.change == 1 && p?.max == nil && p?["mean"] == 2.5)
        #expect(StatPoint(["mean": 1]) == nil)
        #expect(StatPoint(["start": 1000])?.end == Date(timeIntervalSince1970: 1))

        let e = LogbookEntry(["when": 1_700_000_000, "entity_id": "light.l", "state": "on", "context_user_id": "u1",
                              "context_name": "Reggel"])
        #expect(e?.state == "on" && e?.contextUserID == "u1" && e?.contextName == "Reggel")
        #expect(LogbookEntry(["when": 1, "context_entity_id_name": "A", "context_name": "B"])?.contextName == "A")
        #expect(LogbookEntry(["state": "on"]) == nil)
    }
}

@MainActor
@Suite struct TemplateTests {
    @Test func plainTextNeedsNoSubscription() async {
        let store = await connectedStore(MockBackend())
        let t = TemplateResult()
        await t.subscribe("Szia", store: store)
        #expect(t.value == "Szia")
    }

    @Test func liveTemplateFollowsState() async {
        let mock = MockBackend(states: ["sensor.t": state("21")])
        let store = await connectedStore(mock)
        let t = TemplateResult()
        await t.subscribe("{{ states('sensor.t') }} fok", store: store)
        #expect(t.value?.string == "21 fok")
        mock.replaceStates(["sensor.t": state("22")])
        #expect(t.value?.string == "22 fok")
        t.cancel(store: store)
        mock.replaceStates(["sensor.t": state("23")])
        #expect(t.value?.string == "22 fok") // unsubscribed
    }

    @Test func listedResult() async {
        let mock = MockBackend(templates: ["{{ x }}": "kész"])
        let store = await connectedStore(mock)
        let t = TemplateResult()
        await t.subscribe("{{ x }}", store: store)
        #expect(t.value == "kész")
    }
}

@MainActor
@Suite struct LogbookModelTests {
    @Test func loadsNewestFirst() async {
        let store = await connectedStore(MockBackend(states: ["light.l": state("on")]))
        let m = LogbookModel()
        #expect(!m.loaded)
        await m.load(store, entityID: "light.l", hours: 48)
        #expect(m.loaded && !m.failed)
        #expect(!m.entries.isEmpty)
        #expect(m.entries.map(\.when) == m.entries.map(\.when).sorted(by: >))
        #expect(m.entries.allSatisfy { $0.entityID == "light.l" })
    }
}
