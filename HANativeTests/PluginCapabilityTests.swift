import Foundation
import Testing
@testable import HANative

@MainActor
@Suite struct PluginCapabilityTests {
    func manifest(_ perms: JSON) -> PluginManifest {
        try! PluginManifest(["id": "tt", "name": "T", "version": "1.0.0", "description": "d", "author": ["name": "a"], "license": "MIT",
                             "source": "https://x.y", "cardTypes": ["custom:t-card"], "sdk": "^0.1.0", "permissions": perms])
    }

    let hello: JSON = ["entities": ["fromConfig": true, "configKeys": ["sensor", "light"]], "services": ["light.toggle"], "storage": 4096]
    let config: JSON = ["type": "custom:t-card", "sensor": "sensor.t", "light": "light.a", "other": "light.b", "name": "lock.front"]

    @Test func entitiesComeOnlyFromDeclaredKeys() {
        let c = PluginCapabilities(manifest: manifest(hello), config: config)
        #expect(c.entities == ["sensor.t", "light.a"])
        #expect(!c.canRead("light.b")) // entity-shaped, but not at a declared key
    }

    @Test func defaultKeys() {
        let c = PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true]]),
                                   config: ["entity": "light.a", "entities": ["sensor.x", ["entity": "switch.y"]], "row": ["entity": "fan.z"], "x": "light.no"])
        #expect(c.entities == ["light.a", "sensor.x", "switch.y", "fan.z"])
    }

    @Test func services() {
        let c = PluginCapabilities(manifest: manifest(hello), config: config)
        if case .failure = c.checkService(["domain": "light", "service": "toggle", "data": ["entity_id": "light.a"]]) { Issue.record("allowed call denied") }
        let denied: [JSON] = [
            ["domain": "light", "service": "turn_off", "data": ["entity_id": "light.a"]],          // not in the manifest
            ["domain": "light", "service": "toggle", "data": ["entity_id": "light.b"]],           // target not allowed
            ["domain": "light", "service": "toggle", "data": ["entity_id": ["light.a", "light.b"]]],
            ["domain": "light", "service": "toggle", "data": [:]],                                 // no target (would hit all)
            ["domain": "light", "service": "toggle", "data": ["entity_id": "all"]],
            ["domain": "light", "service": "toggle", "data": ["entity_id": "light.a", "area_id": "kitchen"]],
            ["domain": "light", "service": "toggle", "target": ["device_id": "abc"], "data": ["entity_id": "light.a"]],
            ["domain": "light", "service": "toggle", "data": ["entity_id": "light.a", "brightness": "{{ states('lock.front') }}"]],
        ]
        for d in denied {
            guard case .failure(let e) = c.checkService(d) else { Issue.record("allowed: \(d)"); continue }
            #expect(e.code == "EDENIED", "\(d)")
        }
    }

    @Test func targetMergesIntoData() {
        let c = PluginCapabilities(manifest: manifest(hello), config: config)
        guard case .success(let call) = c.checkService(["domain": "light", "service": "toggle", "target": ["entity_id": "light.a"]]) else {
            Issue.record("denied"); return
        }
        #expect(call.data["entity_id"] == ["light.a"])
    }

    @Test func sensitiveDomainsNeedExplicitConsent() {
        let cfg: JSON = ["entity": "lock.front", "entities": ["cover.garage", "cover.blind", "light.a"]]
        let classes = ["cover.garage": "garage", "cover.blind": "shade"]
        let plain = PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true]]), config: cfg, deviceClass: { classes[$0] })
        #expect(plain.entities == ["cover.blind", "light.a"])
        let asked = PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true, "sensitiveDomains": ["lock", "cover"]]]),
                                       config: cfg, deviceClass: { classes[$0] })
        #expect(asked.entities == ["lock.front", "cover.garage", "cover.blind", "light.a"])
        #expect(asked.sensitive == ["lock.front", "cover.garage"])
    }

    @Test func servicesFromConfigNeverGrantDangerousOnes() {
        let m = manifest(["entities": ["fromConfig": true], "servicesFromConfig": ["keys": ["tap_action.service", "buttons[].service"]]])
        let cfg: JSON = ["entity": "light.a", "tap_action": ["service": "light.turn_on"],
                         "buttons": [["service": "shell_command.wipe"], ["service": "homeassistant.restart"], ["service": "script.turn_on"],
                                     ["service": "notify.mobile"], ["service": "lock.unlock"], ["service": "switch.toggle"]]]
        let c = PluginCapabilities(manifest: m, config: cfg)
        #expect(c.services == ["light.turn_on", "switch.toggle"])
    }

    @Test func manifestCantGrantNeverGranted() {
        let c = PluginCapabilities(manifest: manifest(["services": ["homeassistant.restart", "shell_command.x", "light.toggle"]]), config: [:])
        #expect(c.services == ["light.toggle"])
    }

    @Test func semver() {
        let v = SemVer("0.1.3")!
        #expect(v.satisfies("^0.1.0") && !v.satisfies("^0.2.0") && v.satisfies(">=0.1.0 <0.3.0") && !v.satisfies("~0.1.4"))
        #expect(SemVer("1.4.0")!.satisfies("^1.2.0") && !SemVer("2.0.0")!.satisfies("^1.2.0"))
        #expect(!v.satisfies("garbage"))
    }

    @Test func permissionSubsets() {
        let granted: JSON = ["entities": ["fromConfig": true], "services": ["light.toggle"], "storage": 4096, "integrations": ["homatic_hello"]]
        let profiles = ["homatic_hello": 1]
        #expect(PluginPermissions.isSubset(["entities": ["fromConfig": true], "services": ["light.toggle"], "storage": 1024], of: granted, grantedProfiles: profiles))
        #expect(!PluginPermissions.isSubset(["services": ["light.toggle", "light.turn_off"]], of: granted, grantedProfiles: profiles))
        #expect(!PluginPermissions.isSubset(["storage": 8192], of: granted, grantedProfiles: profiles))
        #expect(!PluginPermissions.isSubset(["integrations": ["homatic_hello"]], of: granted, grantedProfiles: [:]))
    }
}

@MainActor
@Suite struct IntegrationProfileTests {
    let profile = IntegrationProfiles.hello

    @Test func requestValidation() {
        let allowed: Set<String> = ["light.a"]
        #expect(profile.ws["homatic_hello/greeting"]?.request.validate([:], allowed: allowed) == nil)
        #expect(profile.ws["homatic_hello/greeting"]?.request.validate(["entity_id": "light.a"], allowed: allowed)?.code == "EDENIED")
        #expect(profile.ws["homatic_hello/secret"] == nil)
        let wave = profile.restRule(method: "POST", path: "homatic_hello/wave")!
        #expect(wave.body.validate(["entity_id": "light.a"], allowed: allowed) == nil)
        #expect(wave.body.validate(["entity_id": "lock.front"], allowed: allowed)?.code == "EDENIED")
        #expect(wave.body.validate(["entity_id": "light.a", "extra": 1], allowed: allowed)?.code == "EDENIED")
        #expect(wave.body.validate([:], allowed: allowed)?.code == "EINVALID")
        #expect(profile.restRule(method: "GET", path: "homatic_hello/wave") == nil)
        #expect(PayloadShape.string(max: 50).validate("{{ states('lock.x') }}", allowed: [])?.code == "EDENIED")
    }

    @Test func responseFilterStripsEverythingElse() {
        let f = profile.ws["homatic_hello/greeting"]!.filter
        let out = f(["text": "hi", "count": 3, "entities": [["entity_id": "lock.front", "state": "unlocked"]], "token": "secret"], ["light.a"])
        #expect(out == ["text": "hi", "count": 3])
        #expect(profile.events["homatic_hello_updated"]!(["count": 2, "entity_id": "lock.front"], []) == ["count": 2])
    }

    @Test func restPaths() {
        for bad in ["../auth", "homatic_hello/../states", "homatic_hello/%2e%2e", "homatic_hello//wave", "homatic_hello/wave?x=1",
                    "homatic_hello/wave#f", "/homatic_hello/wave", "Homatic/Wave", ""] {
            #expect(!HARest.isValidPath(bad), "\(bad)")
        }
        #expect(HARest.isValidPath("homatic_hello/wave"))
    }

    @Test func restRefusesRedirects() async throws {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [RedirectingProtocol.self]
        let session = URLSession(configuration: c, delegate: HARest.NoRedirects.shared, delegateQueue: nil)
        var req = URLRequest(url: URL(string: "https://ha.example/api/homatic_hello/wave")!)
        req.setValue("Bearer SECRET", forHTTPHeaderField: "Authorization")
        let (_, resp) = try await session.data(for: req, delegate: HARest.NoRedirects.shared)
        #expect((resp as? HTTPURLResponse)?.statusCode == 302)
        #expect(RedirectingProtocol.followed == false)
    }

    @Test func restAgainstMockBackend() async throws {
        let mock = MockBackend()
        let store = await connectedStore(mock)
        let r = try await HARest.post(store.connection, path: "homatic_hello/wave", body: ["entity_id": "light.a"])
        #expect(r == ["count": 1])
        #expect(mock.calls.last == "POST homatic_hello/wave light.a")
        await #expect(throws: HARest.Failure.badPath) { try await HARest.post(store.connection, path: "../x", body: [:]) }
    }
}

/// Answers every request with a 302 to another host; records whether the redirect was followed.
final class RedirectingProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var followed = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.host == "evil.example" { Self.followed = true }
        let to = URL(string: "https://evil.example/steal")!
        let resp = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": to.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: resp)
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
