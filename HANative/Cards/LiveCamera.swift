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
                HAAsyncImage(url: url, transaction: .init(animation: .easeInOut)) { phase in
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

/// `camera_view: live`: the camera's shared stream (`CameraStreams`) – transparent until the first frame, the card's
/// still shows through meanwhile. Runs only while on screen; a route switch restarts it (the stream URLs belong to one base URL).
struct LiveCameraView: View {
    let entityID: String
    let contain: Bool
    /// The first frame is on screen (the card stops refreshing its still).
    @Binding var playing: Bool
    @Environment(HAStore.self) private var store
    @State private var stream: CameraStream?

    var body: some View {
        Group {
            switch stream?.source {
            case .hls(let player):
                HLSPlayer(player: player, contain: contain, onReady: { playing = $0 })
            case .mjpeg:
                if let frame = stream?.frame {
                    if contain { Image(uiImage: frame).resizable().scaledToFit() } else { Image(uiImage: frame).resizable().scaledToFill() }
                }
            case nil:
                Color.clear
            }
        }
        .allowsHitTesting(false)
        .onChange(of: stream?.frame != nil, initial: true) { if stream?.source == .mjpeg { playing = $1 } }
        .onChange(of: stream?.source) { _, src in playing = src == .mjpeg && stream?.frame != nil }
        .task(id: store.connection.baseURL) {
            let cameras: CameraStreams = store.cameras
            let s = cameras.acquire(entityID)
            stream = s
            try? await Task.sleep(nanoseconds: .max)  // until the view leaves (or the route switches)
            cameras.release(entityID)
        }
    }
}

/// One live stream per camera, shared by every view showing it (dashboard card, more-info, its sideways full screen):
/// opening, turning or closing doesn't reconnect, and HA serves one connection instead of one per view. A stream outlives
/// its last view by `linger`; it stops in the background and restarts on return if still on screen.
@MainActor
final class CameraStreams {
    var linger: Duration = .seconds(5)
    private weak var store: HAStore?
    private var streams: [String: CameraStream] = [:]
    private var users: [String: Int] = [:]
    private var teardown: [String: Task<Void, Never>] = [:]
    private var foreground = true
    private var observers: [NSObjectProtocol] = []

    init(store: HAStore) {
        self.store = store
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setForeground(false) }
            },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setForeground(true) }
            },
        ]
    }

    /// The camera's stream, started (or restarted on a new base URL) if needed. Balance with `release`.
    func acquire(_ entityID: String) -> CameraStream {
        teardown.removeValue(forKey: entityID)?.cancel()
        users[entityID, default: 0] += 1
        let s = streams[entityID] ?? CameraStream(entityID: entityID, store: store!)
        streams[entityID] = s
        if foreground { s.start() }
        return s
    }

    func release(_ entityID: String) {
        users[entityID, default: 1] -= 1
        guard users[entityID] == 0 else { return }
        // Holds the stream itself: it stops even if the store (server switch) is gone by then.
        let stream = streams[entityID]
        teardown[entityID] = Task { [weak self, linger] in
            try? await Task.sleep(for: linger)
            guard !Task.isCancelled else { return }
            stream?.stop()
            self?.teardown[entityID] = nil
            self?.users[entityID] = nil
        }
    }

    func setForeground(_ on: Bool) {
        foreground = on
        for (id, s) in streams {
            if on, users[id, default: 0] > 0 { s.start() } else if !on { s.stop() }
        }
    }
}

/// One camera's stream: HLS through AVPlayer when the camera can stream (`camera/capabilities`), else HA's MJPEG proxy
/// (`/api/camera_proxy_stream`), reconnecting after drops.
@Observable
@MainActor
final class CameraStream {
    enum Source: Equatable { case hls(AVPlayer), mjpeg }

    let entityID: String
    private(set) var source: Source?
    /// MJPEG: the newest frame. Kept across a stop – shown again on a quick return, dropped when stale.
    private(set) var frame: UIImage?
    /// Connections opened so far (tests: a view joining a running stream doesn't open another).
    @ObservationIgnored private(set) var starts = 0
    @ObservationIgnored private weak var store: HAStore?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var base: URL?
    @ObservationIgnored private var frameDate = Date.distantPast
    /// With a client certificate: loads the HLS stream for AVPlayer (which doesn't hold on to it).
    @ObservationIgnored private var hlsLoader: CertificateAssetLoader?

    init(entityID: String, store: HAStore) {
        self.entityID = entityID
        self.store = store
    }

    /// Starts unless already running on the current base URL.
    func start() {
        let base = store?.connection.baseURL
        guard task == nil || base != self.base else { return }
        stop()
        self.base = base
        starts += 1
        if Date().timeIntervalSince(frameDate) > 30 { frame = nil }
        task = Task { await run() }
    }

    func stop() {
        task?.cancel()
        task = nil
        if case .hls(let player) = source { player.pause() }
        source = nil
        hlsLoader = nil
    }

    private func run() async {
        #if DEBUG
        if let mock = store?.connection.mock {  // offline catalog: a still "live" frame, or none (the still stands in)
            if let img = mock.liveCameraFrame(entityID) { source = .mjpeg; show(img) }
            return
        }
        #endif
        guard store?.connection.baseURL != nil else { return }
        if let url = await hlsURL(), !Task.isCancelled {
            await playHLS(url)
        }
        guard !Task.isCancelled else { return }
        source = .mjpeg
        // Reconnects after a drop (HA restart, network switch) with a fresh token.
        while !Task.isCancelled {
            guard let u = mjpegURL() else { return }
            let reader = MJPEGReader { [weak self] img in
                Task { @MainActor in self?.show(img) }
            }
            await reader.read(u)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    private func show(_ img: UIImage) {
        guard task != nil else { return }  // a late frame after stop
        frame = img
        frameDate = Date()
    }

    /// Plays until cancelled; returns early when it fails or doesn't play for 15 s (slow start, or the stream died and
    /// AVPlayer keeps waiting) – MJPEG takes over.
    private func playHLS(_ url: URL) async {
        // Muted, and never interrupts the user's music.
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        let (asset, loader) = CertificateAssetLoader.asset(url)
        hlsLoader = loader
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 1
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        source = .hls(player)
        player.play()
        var waiting = 0
        while !Task.isCancelled, item.status != .failed, waiting < 15 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            waiting = player.timeControlStatus == .playing ? 0 : waiting + 1
        }
        player.pause()
    }

    /// The HLS playlist, if the camera supports it (needs the `stream` integration).
    private func hlsURL() async -> URL? {
        guard let store, let caps = try? await store.connection.command(["type": "camera/capabilities", "entity_id": .string(entityID)], timeout: 5),
              caps["frontend_stream_types"]?.array?.contains(where: { $0.string == "hls" }) == true,
              let res = try? await store.connection.command(["type": "camera/stream", "entity_id": .string(entityID), "format": "hls"], timeout: 10),
              let path = res["url"]?.string
        else { return nil }
        return store.connection.absolute(path)
    }

    /// Read on every (re)connect: `entity_picture` carries the camera's access token, which HA rotates.
    private func mjpegURL() -> URL? {
        guard let store, let pic = store.entity(entityID).attributes["entity_picture"]?.string, pic.contains("/api/camera_proxy/") else { return nil }
        return store.connection.absolute(pic.replacingOccurrences(of: "/api/camera_proxy/", with: "/api/camera_proxy_stream/"))
    }
}

// MARK: - HLS

/// A layer on the shared player: each view draws it, so the card and the more-info show the same playback.
private struct HLSPlayer: UIViewRepresentable {
    let player: AVPlayer
    let contain: Bool
    let onReady: (Bool) -> Void

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.attach(player, onReady: onReady)
        return v
    }

    func updateUIView(_ v: PlayerView, context: Context) {
        if v.playerLayer.player !== player { v.attach(player, onReady: onReady) }
        v.playerLayer.videoGravity = contain ? .resizeAspect : .resizeAspectFill
    }

    static func dismantleUIView(_ v: PlayerView, coordinator: ()) { v.detach() }
}

private final class PlayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private var observer: NSKeyValueObservation?

    func attach(_ player: AVPlayer, onReady: @escaping (Bool) -> Void) {
        playerLayer.player = player
        playerLayer.opacity = 0
        observer = playerLayer.observe(\.isReadyForDisplay, options: [.initial]) { layer, _ in
            DispatchQueue.main.async {
                layer.opacity = layer.isReadyForDisplay ? 1 : 0
                onReady(layer.isReadyForDisplay)
            }
        }
    }

    func detach() {
        observer = nil
        playerLayer.player = nil
    }
}

// MARK: - MJPEG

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

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = HATLSDelegate.answer(challenge)
        completionHandler(disposition, credential)
    }
}
