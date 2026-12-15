import CoreLocation
import Foundation
import Testing
@testable import HANative

/// Location tracking: which HA zones iOS watches, and the `update_location` data HA gets.
@Suite struct LocationTests {
    private func zone(_ id: String, _ lat: Double, _ lon: Double, radius: Double? = nil) -> EntityModel {
        let e = EntityModel(id: id)
        e.attributes = ["latitude": .number(lat), "longitude": .number(lon)]
        if let radius { e.attributes["radius"] = .number(radius) }
        return e
    }

    @Test func zonesHomeFirstThenNearest() {
        let states = [zone("zone.far", 47.0, 19.0), zone("zone.near", 47.5, 19.05, radius: 50),
                      zone("zone.home", 47.6, 19.1, radius: 200), EntityModel(id: "zone.broken"), zone("light.x", 47.5, 19.05)]
        let here = CLLocation(latitude: 47.5, longitude: 19.05)
        let zones = LocationTracker.zones(from: states, near: here)
        #expect(zones.map(\.id) == ["zone.home", "zone.near", "zone.far"])
        #expect(zones[0].radius == 200)
        #expect(zones[1].radius == 100) // iOS watches small regions badly: at least 100 m
        #expect(zones[2].radius == 100) // HA's default
    }

    @Test func zonesCappedAtWhatIOSWatches() {
        let states = (0..<30).map { zone("zone.z\($0)", 47 + Double($0) / 100, 19) }
        #expect(LocationTracker.zones(from: states, near: nil).count == LocationTracker.maxZones)
    }

    @Test func payloadLeavesOutInvalidValues() {
        let l = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 47.5, longitude: 19.05), altitude: 120.4,
                           horizontalAccuracy: 12.6, verticalAccuracy: -1, course: -1, speed: 3.2, timestamp: Date())
        let d = LocationTracker.payload(l, battery: 0.83)
        #expect(d["gps"] == .array([.number(47.5), .number(19.05)]))
        #expect(d["gps_accuracy"] == .number(13))
        #expect(d["battery"] == .number(83))
        #expect(d["speed"] == .number(3))
        #expect(d["course"] == nil)
        #expect(d["altitude"] == nil)
        #expect(LocationTracker.payload(l, battery: -1)["battery"] == nil) // simulator / unknown
    }

    @Test func trackerEntityFollowsService() {
        let r = PushRegistration(webhookID: "x", pushToken: nil, service: "mobile_app_istis_iphone_homatic")
        #expect(r.trackerEntity == "device_tracker.istis_iphone_homatic")
    }

    @Test func registrationWithoutPushTokenDecodes() throws {
        let old = try JSONEncoder().encode(PushRegistration(webhookID: "x", pushToken: "prod:00", service: "s"))
        #expect(try JSONDecoder().decode(PushRegistration.self, from: old).pushToken == "prod:00")
        let none = Data(#"{"webhookID":"x","service":"s"}"#.utf8)
        #expect(try JSONDecoder().decode(PushRegistration.self, from: none).pushToken == nil)
    }
}
