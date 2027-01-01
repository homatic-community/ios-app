import Foundation
import Testing
@testable import HANative

/// Doorbell calls: guessing the setup, what counts as a ring, the automation the app writes, the VoIP push payload.
@MainActor @Suite struct DoorbellTests {
    /// The Hikvision Doorbell add-on's entities (as on the real server), plus noise.
    private static let hikvision = ["sensor.main_door_call_state", "button.main_door_answer_call_2", "button.main_door_hangup_call_2",
                                    "button.main_door_reject_call_2", "switch.main_door_door_relay_0", "switch.main_door_door_relay_1",
                                    "event.main_door_ring", "camera.192_168_2_151", "sensor.kinti_homerseklet"]

    @Test func detectsHikvision() throws {
        let c = try #require(DoorbellConfig.detect(ids: Self.hikvision, attributes: { id in
            id == "switch.main_door_door_relay_0" ? ["friendly_name": "Bejárati ajtó"] : [:]
        }, device: { _ in nil }))
        #expect(c.signal == "sensor.main_door_call_state")
        #expect(c.ringValue == "ringing")
        #expect(c.answer == "button.main_door_answer_call_2")
        #expect(c.hangup == "button.main_door_hangup_call_2")
        #expect(c.unlock == "switch.main_door_door_relay_0")
        #expect(c.name == "Bejárati ajtó")
        #expect(c.camera == nil) // the add-on has no camera of its own: picked in the settings
    }

    @Test func hikvisionWithIndoorStationAnswersAndReleasesOnIt() throws {
        // Sorted like HA's entity list: the indoor station's call state comes first.
        let ids = (Self.hikvision + ["button.indoor_reject_call", "button.indoor_answer_call", "button.indoor_hangup_call",
                                     "button.indoor_broadcast_on", "sensor.indoor_call_state", "switch.indoor_door_1_relay"]).sorted()
        let c = try #require(DoorbellConfig.detect(ids: ids, attributes: { _ in [:] }, device: { _ in nil }))
        #expect(c.signal == "sensor.main_door_call_state")
        #expect(c.unlock == "switch.main_door_door_relay_0")
        #expect(c.answer == "button.indoor_answer_call")
        #expect(c.hangup == "button.indoor_hangup_call")
        #expect(c.hangUpOnAnswer == true)
        #expect(DoorbellConfig(payload: c.payload) == c)
    }

    @Test func savedSetupWithoutTheNewFieldStillLoads() throws {
        let old = #"{"name":"Kapu","signal":"sensor.main_door_call_state","answer":"button.a"}"#
        let c = try JSONDecoder().decode(DoorbellConfig.self, from: Data(old.utf8))
        #expect(c.hangUpOnAnswer == nil)
        #expect(c.answer == "button.a")
    }

    @Test func redetectKeepsTheUsersPicks() {
        let saved = DoorbellConfig(name: "Kapu", signal: "sensor.main_door_call_state", camera: "camera.kapu",
                                   answer: "button.main_door_answer_call_2", go2rtcStream: "kapu")
        let detected = DoorbellConfig(name: "Bejárati ajtó", signal: "sensor.main_door_call_state", answer: "button.indoor_reject_call")
        let n = saved.redetected(detected)
        #expect(n.answer == "button.indoor_reject_call")
        #expect(n.camera == "camera.kapu")
        #expect(n.go2rtcStream == "kapu")
        #expect(n.name == "Kapu")
    }

    @Test func detectsADoorbellEventWithItsDevice() throws {
        let ids = ["event.front_doorbell", "camera.front", "lock.front", "camera.garden", "event.other"]
        let devices = ["event.front_doorbell": "d1", "camera.front": "d1", "lock.front": "d1", "camera.garden": "d2"]
        let c = try #require(DoorbellConfig.detect(ids: ids, attributes: { id in
            id == "event.front_doorbell" ? ["device_class": "doorbell", "friendly_name": "Front door"] : [:]
        }, device: { devices[$0] }))
        #expect(c.signal == "event.front_doorbell")
        #expect(c.camera == "camera.front")
        #expect(c.unlock == "lock.front")
        #expect(c.signalKind == .event)
        #expect(!c.hasEndSignal)
        #expect(c.unlockService! == ("lock", "unlock"))
    }

    @Test func nothingToDetect() {
        #expect(DoorbellConfig.detect(ids: ["sensor.a", "event.b"], attributes: { _ in [:] }, device: { _ in nil }) == nil)
    }

    @Test func ringsAndEnds() {
        let sensor = DoorbellConfig(name: "Kapu", signal: "sensor.main_door_call_state", ringValue: "ringing")
        #expect(sensor.isRing("ringing", previous: "idle"))
        #expect(!sensor.isRing("ringing", previous: "ringing"))
        #expect(!sensor.isRing("idle", previous: "ringing"))
        #expect(sensor.isOver("dismissed"))
        #expect(!sensor.isOver("ringing"))
        #expect(!sensor.isOver("unavailable")) // a dropout isn't the end of the ring

        let event = DoorbellConfig(name: "Kapu", signal: "event.front_doorbell")
        #expect(event.isRing("2027-01-01T10:00:01+00:00", previous: "2026-12-31T15:16:46+00:00"))
        #expect(!event.isRing("2027-01-01T10:00:01+00:00", previous: "unavailable")) // back after a reconnect
        #expect(!event.isRing("unavailable", previous: "2027-01-01T10:00:01+00:00"))

        let binary = DoorbellConfig(name: "Kapu", signal: "binary_sensor.bell")
        #expect(binary.isRing("on", previous: "off"))
        #expect(binary.isOver("off"))
    }

    @Test func unlockServices() {
        func service(_ id: String) -> String? {
            DoorbellConfig(name: "", signal: "event.x", unlock: id).unlockService.map { "\($0.domain).\($0.service)" }
        }
        #expect(service("switch.main_door_door_relay_0") == "homeassistant.turn_on")
        #expect(service("button.open") == "button.press")
        #expect(service("script.open_gate") == "script.turn_on")
        #expect(service("lock.front") == "lock.unlock")
    }

    @Test func payloadRoundTrip() throws {
        let c = DoorbellConfig(name: "Bejárat", signal: "sensor.main_door_call_state", ringValue: "ringing", camera: "camera.kapu",
                               unlock: "switch.main_door_door_relay_0", answer: "button.a", hangup: "button.h", go2rtcStream: "kapu")
        #expect(DoorbellConfig(payload: c.payload) == c)
    }

    @Test func voipPushPayload() throws {
        let payload: [AnyHashable: Any] = ["homatic_call": ["id": "1767261346", "name": "Bejárat", "signal": "event.front_doorbell",
                                                            "camera": "camera.front"]]
        let (c, id) = try #require(DoorbellVoIP.call(from: payload))
        #expect(id == "1767261346")
        #expect(c.name == "Bejárat")
        #expect(c.camera == "camera.front")
        #expect(DoorbellVoIP.call(from: ["aps": ["alert": "x"]]) == nil)
    }

    @Test func automationRingsTheDevices() throws {
        let c = DoorbellConfig(name: "Bejárat", signal: "sensor.main_door_call_state", ringValue: "ringing", camera: "camera.kapu")
        let a = DoorbellAutomation.build(c, services: ["mobile_app_lilla_iphone_homatic", "mobile_app_istvan_iphone_homatic"],
                                         message: "Csengetnek")
        #expect(a["id"]?.string == "homatic_doorbell_sensor_main_door_call_state")
        #expect(a["triggers"]?[0]?["entity_id"]?.string == "sensor.main_door_call_state")
        #expect(a["triggers"]?[0]?["to"]?.string == "ringing")
        #expect(DoorbellAutomation.services(in: a) == ["mobile_app_istvan_iphone_homatic", "mobile_app_lilla_iphone_homatic"])
        let call = try #require(a["actions"]?[0]?["data"]?["data"]?["homatic_call"])
        #expect(call["id"]?.string == DoorbellAutomation.idTemplate)
        #expect(call["camera"]?.string == "camera.kapu")
        #expect(a["actions"]?[0]?["data"]?["title"]?.string == "Bejárat")
        #expect(a["actions"]?[0]?["data"]?["data"]?["ttl"]?.int == 0)
    }

    @Test func eventAutomationSkipsReconnects() {
        let a = DoorbellAutomation.build(DoorbellConfig(name: "Kapu", signal: "event.front_doorbell"), services: ["x"])
        #expect(a["triggers"]?[0]?["not_from"]?.array?.count == 2)
        #expect(a["triggers"]?[0]?["to"] == nil)
    }

    @Test func ringIDMatchesTheAutomation() {
        // `{{ as_timestamp(trigger.to_state.last_changed) | int }}`: whole seconds.
        #expect(DoorbellWatcher.ringID(Date(timeIntervalSince1970: 1_767_261_346.515)) == "1767261346")
    }

    @Test func sameRingSameCallKitUUID() {
        #expect(DoorbellCall.uuid(for: "1767261346") == DoorbellCall.uuid(for: "1767261346"))
        #expect(DoorbellCall.uuid(for: "1767261346") != DoorbellCall.uuid(for: "1767261347"))
    }

    @Test func testRingsAreMarked() {
        let c = DoorbellConfig(name: "Kapu", signal: "sensor.x")
        #expect(DoorbellCall(id: "test-\(UUID().uuidString)", config: c, viaCallKit: false).isTest)
        #expect(!DoorbellCall(id: "1767261346", config: c, viaCallKit: false).isTest)
    }

    @Test func pushTokenWithVoIP() {
        let t = PushRegistration.token(Data([0x0a, 0xff]), voip: Data([0x01]))
        #expect(t == "sandbox:0aff;voip:01")
        #expect(PushRegistration.hasVoIP(t))
        #expect(!PushRegistration.hasVoIP(PushRegistration.token(Data([0x0a]))))
    }
}
