import Foundation
import Testing
import UserNotifications
@testable import HANative

/// The HA notification `data` the relay forwards under `homatic` (Companion format).
@Suite struct PushTests {
    private func content(_ data: [String: Any]) -> PushContent? { PushContent(["aps": [:], "homatic": data]) }

    @Test func missingDataIsNotOurs() {
        #expect(PushContent(["aps": ["alert": "x"]]) == nil)
    }

    @Test func actionsBecomeACategory() throws {
        let c = try #require(content(["actions": [
            ["action": "CANCEL", "title": "Cancel", "destructive": true],
            ["action": "REPLY", "title": "Reply", "behavior": "textInput"],
            ["title": "no id"],
        ]]))
        #expect(c.actions.map(\.id) == ["CANCEL", "REPLY"])
        let category = try #require(c.category)
        #expect(category.actions.count == 2)
        #expect(category.actions[0].options.contains(.destructive))
        #expect(category.actions[1] is UNTextInputNotificationAction)
        // Same buttons → same category; different → different.
        #expect(content(["actions": [["action": "CANCEL", "title": "Cancel", "destructive": true],
                                     ["action": "REPLY", "title": "Reply", "behavior": "textInput"]]])?.category?.identifier
                == category.identifier)
        #expect(content(["actions": [["action": "CANCEL", "title": "Mégse"]]])?.category?.identifier != category.identifier)
        #expect(content(["tag": "x"])?.category == nil)
    }

    @Test func images() {
        #expect(content(["image": "/api/image/x.jpg"])?.image == .ha("api/image/x.jpg"))
        #expect(content(["attachment": ["url": "https://example.com/a.png"]])?.image
                == .external(URL(string: "https://example.com/a.png")!))
        #expect(content(["image": "http://example.com/a.png"])?.image == nil) // no cleartext fetches
        #expect(content(["entity_id": "camera.bejarat"])?.image == .ha("api/camera_proxy/camera.bejarat"))
        #expect(content(["entity_id": "light.x"])?.image == nil)
    }

    @Test func tapLink() {
        #expect(content(["entity_id": "lock.bejarati_ajto"])?.link?.absoluteString == "homatic://entity/lock.bejarati_ajto")
        #expect(content(["url": "homatic://entity/light.x"])?.link?.absoluteString == "homatic://entity/light.x")
        #expect(content(["url": "https://example.com"])?.link == nil)
    }

    @Test func actionEventMatchesCompanion() {
        let c = content(["tag": "lights", "action_data": ["entity_id": "light.x"]])!
        let e = c.actionEvent("CANCEL_LIGHTS_OFF", reply: "ok")
        #expect(e["type"]?.string == "fire_event")
        #expect(e["data"]?["event_type"]?.string == "mobile_app_notification_action")
        let d = e["data"]?["event_data"]
        #expect(d?["action"]?.string == "CANCEL_LIGHTS_OFF")
        #expect(d?["reply_text"]?.string == "ok")
        #expect(d?["tag"]?.string == "lights")
        #expect(d?["entity_id"]?.string == "light.x")
    }

    @Test func deviceNameAndService() {
        let name = PushRegistration.deviceName(user: "Istvan Makary", model: "iPhone")
        #expect(name == "Istvan Makary’s iPhone Homatic")
        // Same slug as HA's: the Companion app's "Istvan Makary’s iPhone" is mobile_app_istvan_makarys_iphone.
        #expect(PushRegistration.service(deviceName: name) == "mobile_app_istvan_makarys_iphone_homatic")
        #expect(PushRegistration.service(deviceName: "Makáry István iPhone-ja") == "mobile_app_makary_istvan_iphone_ja")
        #expect(PushRegistration.deviceName(user: " ", model: "iPhone") == "iPhone Homatic")
    }

    /// The registration survives deleting the app (Keychain); without the iOS permission it is not "on".
    @Test func onNeedsRegistrationAndPermission() {
        #expect(PushManager.isOn(registered: true, permission: .authorized))
        #expect(PushManager.isOn(registered: true, permission: .provisional))
        #expect(!PushManager.isOn(registered: true, permission: .notDetermined))
        #expect(!PushManager.isOn(registered: true, permission: .denied))
        #expect(!PushManager.isOn(registered: false, permission: .authorized))
    }

    @Test func pushTokenCarriesEnvironment() {
        #expect(PushRegistration.token(Data([0x0a, 0xff])) == "sandbox:0aff")
    }

    // MARK: - update_registration

    @Test func updateCarriesTheDeviceName() {
        // HA's schema requires device_name: without it the answer is `{}` and nothing is updated.
        let d = PushManager.updateData(["app_version": "0.2.0", "model": "iPhone"], deviceName: "Isti’s iPhone Homatic")
        #expect(d["device_name"]?.string == "Isti’s iPhone Homatic")
        #expect(d["app_version"]?.string == "0.2.0")
    }

    @Test func updateReplies() {
        #expect(PushManager.updateReply(["app_id": "com.istvanmakary.homatic", "device_name": "Isti’s iPhone Homatic"])
                == .updated(deviceName: "Isti’s iPhone Homatic"))
        // Unknown webhook (deleted in HA): 200 with an empty body.
        #expect(PushManager.updateReply(.null) == .gone)
        // `{}`: HA refused the payload – not a reason to forget the device.
        #expect(PushManager.updateReply(.object([:])) == .refused)
    }

    @Test func oldRegistrationsDecodeWithoutADeviceName() throws {
        let old = #"{"webhookID":"w","pushToken":"prod:00","service":"mobile_app_x"}"#
        let r = try JSONDecoder().decode(PushRegistration.self, from: Data(old.utf8))
        #expect(r.deviceName == nil)
        #expect(r.pushToken == "prod:00")
    }
}
