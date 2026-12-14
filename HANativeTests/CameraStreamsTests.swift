import Foundation
import Testing
import UIKit
@testable import HANative

/// One live stream per camera, shared by the card, the more-info and its sideways full screen.
@MainActor
@Suite struct CameraStreamsTests {
    private func store() async -> HAStore {
        let mock = MockBackend(states: ["camera.c": state("idle", ["entity_picture": "/api/camera_proxy/camera.c?token=t"])])
        mock.liveCameras = ["camera.c"]
        let store = await connectedStore(mock)
        store.cameras.linger = .milliseconds(100)
        return store
    }

    @Test func viewsShareOneStream() async {
        let store = await store()
        let card = store.cameras.acquire("camera.c")
        let sheet = store.cameras.acquire("camera.c")
        #expect(card === sheet)
        #expect(card.starts == 1)
        #expect(await waitUntil { card.frame != nil && card.source == .mjpeg })
    }

    /// Card → sheet, or turning the phone: the old view leaves just before the new one comes.
    @Test func quickSwitchDoesntReconnect() async throws {
        let store = await store()
        let s = store.cameras.acquire("camera.c")
        store.cameras.release("camera.c")
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.cameras.acquire("camera.c") === s)
        try await Task.sleep(for: .milliseconds(200))
        #expect(s.starts == 1)
        #expect(s.source != nil)  // still running: a view holds it
    }

    @Test func stopsAfterLastViewLingers() async throws {
        let store = await store()
        let s = store.cameras.acquire("camera.c")
        _ = store.cameras.acquire("camera.c")
        store.cameras.release("camera.c")
        store.cameras.release("camera.c")
        #expect(await waitUntil { s.source != nil })
        #expect(await waitUntil { s.source == nil })
        // Back soon: the last frame shows at once while it reconnects.
        #expect(s.frame != nil)
        _ = store.cameras.acquire("camera.c")
        #expect(s.starts == 2)
    }

    @Test func backgroundStopsAndForegroundResumes() async {
        let store = await store()
        let s = store.cameras.acquire("camera.c")
        #expect(await waitUntil { s.source != nil })
        store.cameras.setForeground(false)
        #expect(s.source == nil)
        // A view appearing meanwhile doesn't start it.
        _ = store.cameras.acquire("camera.c")
        #expect(s.starts == 1)
        store.cameras.setForeground(true)
        #expect(s.starts == 2)
        #expect(await waitUntil { s.source != nil })
    }
}
