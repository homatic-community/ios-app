import AVFoundation
import SwiftUI
import UIKit

/// An entity's picture (reloaded every 10 s) with, when `live`, the camera stream on top – the still stops refreshing
/// once frames show. Picture-entity cards and the camera more-info.
struct CameraFeed: View {
    let entityID: String
    let contain: Bool
    let live: Bool
    @Environment(HAStore.self) private var store
    @State private var tick = 0
    @State private var playing = false

    var body: some View {
        let e = store.entity(entityID)
        let live = live && entityID.hasPrefix("camera.") && e.attributes["entity_picture"] != nil
        ZStack {
            if let pic = e.attributes["entity_picture"]?.string, let url = store.connection.absolute(pic + (pic.contains("?") ? "&" : "?") + "t=\(tick)") {
                AsyncImage(url: url, transaction: .init(animation: .easeInOut)) { phase in
                    if let img = phase.image {
                        if contain { img.resizable().scaledToFit() } else { img.resizable().scaledToFill() }
                    }
                }
            }
            if live { LiveCameraView(entityID: entityID, contain: contain, playing: $playing) }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if !(live && playing) { tick += 1 }
            }
        }
    }
}

/// `camera_view: live`: HLS through AVPlayer when the camera can stream (`camera/capabilities`), else HA's MJPEG proxy
/// (`/api/camera_proxy_stream`). Transparent until the first frame – the card's still shows through meanwhile.
/// Runs only while on screen with the app active; restarts on a route switch (the stream URLs belong to one base URL).
struct LiveCameraView: View {
    let entityID: String
    let contain: Bool
    /// The first frame is on screen (the card stops refreshing its still).
    @Binding var playing: Bool
    @Environment(HAStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var source: Source?

    enum Source: Equatable { case hls(URL), mjpeg }

    private struct Key: Equatable {
        let entityID: String
        let base: URL?
        let active: Bool
    }

    var body: some View {
        Group {
            switch source {
            case .hls(let url):
                HLSPlayer(url: url, contain: contain, onReady: { playing = $0 }, onFail: { source = .mjpeg })
            case .mjpeg:
                MJPEGView(contain: contain, playing: $playing, url: mjpegURL)
            case nil:
                Color.clear
            }
        }
        .allowsHitTesting(false)
        .task(id: Key(entityID: entityID, base: store.connection.baseURL, active: scenePhase == .active)) {
            source = nil
            playing = false
            #if DEBUG
            if store.connection.mock != nil { return }  // offline catalog: the still stands in
            #endif
            guard scenePhase == .active, store.connection.baseURL != nil else { return }
            let hls = await hlsURL()
            guard !Task.isCancelled else { return }
            source = hls.map(Source.hls) ?? .mjpeg
        }
    }

    /// The HLS playlist, if the camera supports it (needs the `stream` integration).
    private func hlsURL() async -> URL? {
        guard let caps = try? await store.connection.command(["type": "camera/capabilities", "entity_id": .string(entityID)], timeout: 5),
              caps["frontend_stream_types"]?.array?.contains(where: { $0.string == "hls" }) == true,
              let res = try? await store.connection.command(["type": "camera/stream", "entity_id": .string(entityID), "format": "hls"], timeout: 10),
              let path = res["url"]?.string
        else { return nil }
        return store.connection.absolute(path)
    }

    /// Read on every (re)connect: `entity_picture` carries the camera's access token, which HA rotates.
    private func mjpegURL() -> URL? {
        guard let pic = store.entity(entityID).attributes["entity_picture"]?.string, pic.contains("/api/camera_proxy/") else { return nil }
        return store.connection.absolute(pic.replacingOccurrences(of: "/api/camera_proxy/", with: "/api/camera_proxy_stream/"))
    }
}

// MARK: - HLS

private struct HLSPlayer: UIViewRepresentable {
    let url: URL
    let contain: Bool
    let onReady: (Bool) -> Void
    let onFail: () -> Void

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.start(url, onReady: onReady, onFail: onFail)
        return v
    }

    func updateUIView(_ v: PlayerView, context: Context) {
        v.playerLayer.videoGravity = contain ? .resizeAspect : .resizeAspectFill
    }

    static func dismantleUIView(_ v: PlayerView, coordinator: ()) { v.stop() }
}

private final class PlayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private var observers: [NSKeyValueObservation] = []
    private var watchdog: Task<Void, Never>?

    func start(_ url: URL, onReady: @escaping (Bool) -> Void, onFail: @escaping () -> Void) {
        // Muted, and never interrupts the user's music.
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 1
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        playerLayer.player = player
        playerLayer.opacity = 0
        observers = [
            item.observe(\.status) { item, _ in
                if item.status == .failed { DispatchQueue.main.async { onFail() } }
            },
            playerLayer.observe(\.isReadyForDisplay) { layer, _ in
                DispatchQueue.main.async {
                    layer.opacity = layer.isReadyForDisplay ? 1 : 0
                    onReady(layer.isReadyForDisplay)
                }
            },
        ]
        player.play()
        // Not playing for 15 s (slow start, or the stream died and AVPlayer keeps waiting) → MJPEG instead.
        watchdog = Task { @MainActor [weak player] in
            var waiting = 0
            while !Task.isCancelled, let player {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                waiting = player.timeControlStatus == .playing ? 0 : waiting + 1
                if waiting >= 15 { onFail(); return }
            }
        }
    }

    func stop() {
        watchdog?.cancel()
        observers = []
        playerLayer.player?.pause()
        playerLayer.player = nil
    }
}

// MARK: - MJPEG

private struct MJPEGView: View {
    let contain: Bool
    @Binding var playing: Bool
    let url: () -> URL?
    @State private var frame: UIImage?

    var body: some View {
        Group {
            if let frame {
                if contain { Image(uiImage: frame).resizable().scaledToFit() } else { Image(uiImage: frame).resizable().scaledToFill() }
            } else {
                Color.clear
            }
        }
        .task {
            // Reconnects after a drop (HA restart, network switch) with a fresh token.
            while !Task.isCancelled {
                guard let u = url() else { return }
                let reader = MJPEGReader { img in
                    Task { @MainActor in
                        frame = img
                        playing = true
                    }
                }
                await reader.read(u)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
}

/// One `multipart/x-mixed-replace` connection: picks complete JPEGs (SOI … EOI) out of the byte stream and decodes
/// only the newest of each chunk, so a slow decode drops frames instead of falling behind.
private final class MJPEGReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let onFrame: @Sendable (UIImage) -> Void
    private let lock = NSLock()
    private var buffer = Data()
    private var session: URLSession?
    private var done: CheckedContinuation<Void, Never>?
    private var finished = false

    private static let soi = Data([0xFF, 0xD8, 0xFF])
    private static let eoi = Data([0xFF, 0xD9])
    private static let maxBuffer = 8 << 20

    init(onFrame: @escaping @Sendable (UIImage) -> Void) { self.onFrame = onFrame }

    /// Streams until the server closes, a network error or task cancellation.
    func read(_ url: URL) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 15
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let s = URLSession(configuration: config, delegate: self, delegateQueue: queue)
                // Created before `finish()` can see the session: a task made on an invalidated session throws (crash in 0.1.1 (10)).
                let task = s.dataTask(with: url)
                let start = lock.withLock {
                    guard !finished else { return false }
                    done = c
                    session = s
                    return true
                }
                if start { task.resume() } else { s.invalidateAndCancel(); c.resume() }
            }
        } onCancel: {
            finish()
        }
    }

    private func finish() {
        let (s, c) = lock.withLock {
            finished = true
            defer { session = nil; done = nil }
            return (session, done)
        }
        s?.invalidateAndCancel()
        c?.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        // Later parts of the multipart body arrive as non-HTTP responses.
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { completionHandler(.cancel); return }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        var newest: Data?
        while let start = buffer.firstRange(of: Self.soi),
              let end = buffer[start.upperBound...].firstRange(of: Self.eoi) {
            newest = buffer[start.lowerBound..<end.upperBound]
            buffer.removeSubrange(buffer.startIndex..<end.upperBound)
        }
        if buffer.count > Self.maxBuffer { buffer.removeAll() }
        if let newest, let img = UIImage(data: newest)?.preparingForDisplay() { onFrame(img) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { finish() }
}
