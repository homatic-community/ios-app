import AVFoundation
import Foundation
import os
@preconcurrency import WebRTC

private let log = Logger(subsystem: "com.istvanmakary.homatic", category: "doorbell")

/// A small Home Assistant WebSocket of its own for a doorbell call: the call may ring with the app in the background
/// or not running at all (VoIP push), where the app's `HAConnection` isn't up. Auth with the saved credentials
/// (`HAQuickClient.endpoint`), commands and subscriptions, nothing else.
@MainActor
final class HASocket {
    private var task: URLSessionWebSocketTask?
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var handlers: [Int: (JSON) -> Void] = [:]
    private(set) var base: URL?

    func open() async throws {
        let (base, token, session) = try await HAQuickClient.endpoint()
        self.base = base
        var c = URLComponents(url: base.appendingPathComponent("api/websocket"), resolvingAgainstBaseURL: false)!
        c.scheme = base.scheme == "https" ? "wss" : "ws"
        let t = session.webSocketTask(with: c.url!)
        t.maximumMessageSize = 4 * 1024 * 1024
        task = t
        t.resume()
        guard try await receive()["type"]?.string == "auth_required" else { throw HAError.server("websocket: no auth_required") }
        try await sendRaw(["type": "auth", "access_token": .string(token)])
        let reply = try await receive()
        guard reply["type"]?.string == "auth_ok" else { throw HAError.authFailed(reply["message"]?.string ?? "auth") }
        Task { await readLoop(t) }
    }

    func close() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        for c in pending.values { c.resume(throwing: HAError.notConnected) }
        pending = [:]
        handlers = [:]
    }

    @discardableResult
    func command(_ msg: JSON) async throws -> JSON {
        let (id, full) = withID(msg)
        return try await withCheckedThrowingContinuation { c in
            pending[id] = c
            Task { do { try await sendRaw(full) } catch { pending.removeValue(forKey: id)?.resume(throwing: error) } }
        }
    }

    /// The subscription's events go to `handler`; returns once HA accepted it.
    func subscribe(_ msg: JSON, handler: @escaping (JSON) -> Void) async throws {
        let (id, full) = withID(msg)
        handlers[id] = handler
        _ = try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSON, Error>) in
            pending[id] = c
            Task { do { try await sendRaw(full) } catch { pending.removeValue(forKey: id)?.resume(throwing: error) } }
        }
    }

    private func withID(_ msg: JSON) -> (Int, JSON) {
        let id = nextID; nextID += 1
        var o = msg.object ?? [:]
        o["id"] = .number(Double(id))
        return (id, .object(o))
    }

    private func sendRaw(_ msg: JSON) async throws {
        guard let task else { throw HAError.notConnected }
        try await task.send(.string(String(decoding: try msg.data(), as: UTF8.self)))
    }

    private func receive() async throws -> JSON {
        guard let task else { throw HAError.notConnected }
        switch try await task.receive() {
        case .string(let s): return try JSON.from(data: Data(s.utf8))
        case .data(let d): return try JSON.from(data: d)
        @unknown default: return .null
        }
    }

    private func readLoop(_ t: URLSessionWebSocketTask) async {
        while task === t {
            guard let msg = try? await receive() else { break }
            let items = msg.array ?? [msg]
            for m in items {
                guard let id = m["id"]?.int else { continue }
                switch m["type"]?.string {
                case "result":
                    if m["success"]?.bool == true { pending.removeValue(forKey: id)?.resume(returning: m["result"] ?? .null) }
                    else {
                        handlers[id] = nil
                        pending.removeValue(forKey: id)?.resume(throwing: HAError.server(m["error"]?["message"]?.string ?? "error"))
                    }
                case "event": handlers[id]?(m["event"] ?? .null)
                default: break
                }
            }
        }
        if task === t { close() }
    }
}

/// How a call's WebRTC offer reaches the camera: HA's own camera WebRTC (`camera/webrtc/offer`), or a go2rtc add-on
/// stream through HA ingress (Hikvision & co: HA's generic camera has no audio backchannel).
@MainActor
protocol DoorbellSignaling: AnyObject {
    var iceServers: [RTCIceServer] { get }
    /// Connects and hands over the offer; answers and remote candidates come through the callbacks.
    func start(offer: String, onAnswer: @escaping (String) -> Void, onCandidate: @escaping (RTCIceCandidate) -> Void,
               onError: @escaping (String) -> Void) async throws
    func send(_ candidate: RTCIceCandidate)
    /// The far end can take our microphone.
    var canTalk: Bool { get }
    func close()
}

/// HA's camera WebRTC. Talk only where HA says the camera can (`two_way_audio`, HA 2026.11+ Labs feature).
@MainActor
final class HACameraSignaling: DoorbellSignaling {
    let camera: String
    private let socket = HASocket()
    private var sessionID: String?
    private var queued: [RTCIceCandidate] = []
    private(set) var iceServers: [RTCIceServer] = []
    private(set) var canTalk = false

    init(camera: String) { self.camera = camera }

    /// Opens the socket and reads the camera's ICE servers and capabilities (before the offer is made).
    func prepare() async throws {
        try await socket.open()
        let caps = try await socket.command(["type": "camera/capabilities", "entity_id": .string(camera)])
        guard caps["frontend_stream_types"]?.array?.contains(where: { $0.string == "web_rtc" }) == true else {
            throw HAError.server("camera has no WebRTC")
        }
        canTalk = caps["two_way_audio"]?.bool == true
        let cfg = try await socket.command(["type": "camera/webrtc/get_client_config", "entity_id": .string(camera)])
        iceServers = DoorbellMedia.iceServers(cfg["configuration"]?["iceServers"])
    }

    func start(offer: String, onAnswer: @escaping (String) -> Void, onCandidate: @escaping (RTCIceCandidate) -> Void,
               onError: @escaping (String) -> Void) async throws {
        try await socket.subscribe(["type": "camera/webrtc/offer", "entity_id": .string(camera), "offer": .string(offer)]) { [weak self] ev in
            guard let self else { return }
            switch ev["type"]?.string {
            case "session":
                self.sessionID = ev["session_id"]?.string
                let q = self.queued; self.queued = []
                q.forEach(self.send)
            case "answer": if let sdp = ev["answer"]?.string { onAnswer(sdp) }
            case "candidate":
                let c = ev["candidate"]
                if let s = c?["candidate"]?.string, !s.isEmpty {
                    onCandidate(RTCIceCandidate(sdp: s, sdpMLineIndex: Int32(c?["sdpMLineIndex"]?.int ?? 0), sdpMid: c?["sdpMid"]?.string))
                }
            case "error": onError(ev["message"]?.string ?? ev["code"]?.string ?? "WebRTC error")
            default: break
            }
        }
    }

    func send(_ candidate: RTCIceCandidate) {
        guard let sessionID else { queued.append(candidate); return }
        var c: [String: JSON] = ["candidate": .string(candidate.sdp), "sdpMLineIndex": .number(Double(candidate.sdpMLineIndex))]
        if let mid = candidate.sdpMid { c["sdpMid"] = .string(mid) }
        let msg: JSON = ["type": "camera/webrtc/candidate", "entity_id": .string(camera), "session_id": .string(sessionID),
                         "candidate": .object(c)]
        Task { try? await socket.command(msg) }
    }

    func close() { socket.close() }
}

/// A go2rtc stream: the go2rtc WebSocket API (`webrtc/offer` / `webrtc/answer` / `webrtc/candidate`), reached through
/// Home Assistant – no port opened, also away from home (Nabu Casa). go2rtc talks to e.g. Hikvision ISAPI two-way
/// audio, so the microphone works. Three ways in, the first that exists:
/// - the Homatic integration's proxy `/api/homatic/go2rtc/ws?src=<stream>` (a doorbell's own stream) – any HA user;
/// - the WebRTC Camera integration (AlexxIT) proxy `/api/webrtc/ws?url=<stream>` with a signed path – any HA user;
/// - the go2rtc add-on's ingress (`<ingress_url>api/ws?src=<stream>` with an ingress session) – admin users only.
@MainActor
final class Go2RTCSignaling: DoorbellSignaling {
    let stream: String
    private let socket = HASocket()
    private var ws: URLSessionWebSocketTask?
    private(set) var iceServers: [RTCIceServer] = []
    let canTalk = true
    private var url: URL?
    private var cookie: String?

    init(stream: String) { self.stream = stream }

    /// The Homatic or the WebRTC Camera proxy if one is there, else the add-on (slug containing "go2rtc"), its ingress
    /// URL and a session.
    func prepare(camera: String?) async throws {
        try await socket.open()
        guard let base = socket.base else { throw HAError.notConnected }
        if let camera, let cfg = try? await socket.command(["type": "camera/webrtc/get_client_config", "entity_id": .string(camera)]) {
            iceServers = DoorbellMedia.iceServers(cfg["configuration"]?["iceServers"])
        }
        if iceServers.isEmpty { iceServers = [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478"])] }
        if let proxy = await signedProxy(base, path: "/api/homatic/go2rtc/ws", query: "src") {
            url = proxy
            log.notice("doorbell media: go2rtc through the Homatic integration")
            return
        }
        if let proxy = await signedProxy(base, path: "/api/webrtc/ws", query: "url") {
            url = proxy
            log.notice("doorbell media: go2rtc through the WebRTC Camera integration")
            return
        }
        let addons = try await socket.command(["type": "supervisor/api", "endpoint": "/addons", "method": "get"])
        guard let slug = addons["addons"]?.array?.compactMap({ $0["slug"]?.string }).first(where: { $0.contains("go2rtc") }) else {
            throw HAError.server(String(localized: "The go2rtc add-on isn't installed."))
        }
        let info = try await socket.command(["type": "supervisor/api", "endpoint": .string("/addons/\(slug)/info"), "method": "get"])
        guard let ingress = info["ingress_url"]?.string else { throw HAError.server("go2rtc: no ingress") }
        let session = try await socket.command(["type": "supervisor/api", "endpoint": "/ingress/session", "method": "post"])
        guard let s = session["session"]?.string else { throw HAError.server("go2rtc: no ingress session") }
        cookie = "ingress_session=\(s)"
        var c = URLComponents(url: base.appendingPathComponent(ingress).appendingPathComponent("api/ws"), resolvingAgainstBaseURL: false)!
        c.scheme = base.scheme == "https" ? "wss" : "ws"
        c.queryItems = [URLQueryItem(name: "src", value: stream)]
        url = c.url
        log.notice("doorbell media: go2rtc through the add-on's ingress")
    }

    /// An integration's signed WebSocket URL, if it answers (a plain GET without the upgrade is refused by it, but
    /// isn't a 404 – neither is a missing integration, nor, for Homatic, another stream than a doorbell's). Signed like
    /// the WebRTC Camera card does: HA signs the path, only `authSig` is taken.
    private func signedProxy(_ base: URL, path endpoint: String, query name: String) async -> URL? {
        let query = name + "=" + (stream.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? stream)
        let path = endpoint + "?" + query
        guard let signed = try? await socket.command(["type": "auth/sign_path", "path": .string(path), "expires": 300])["path"]?.string,
              let sig = signed.split(separator: "&").last(where: { $0.hasPrefix("authSig=") }) ?? signed.split(separator: "?").last(where: { $0.hasPrefix("authSig=") }),
              let probe = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path + "&" + sig)
        else { return nil }
        var req = URLRequest(url: probe)
        req.timeoutInterval = 5
        guard let (_, resp) = try? await URLSession.haShared.data(for: req), (resp as? HTTPURLResponse)?.statusCode != 404 else { return nil }
        var c = URLComponents(url: probe, resolvingAgainstBaseURL: false)!
        c.scheme = base.scheme == "https" ? "wss" : "ws"
        cookie = nil
        return c.url
    }

    func start(offer: String, onAnswer: @escaping (String) -> Void, onCandidate: @escaping (RTCIceCandidate) -> Void,
               onError: @escaping (String) -> Void) async throws {
        guard let url else { throw HAError.notConnected }
        var req = URLRequest(url: url)
        if let cookie { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let t = URLSession.haShared.webSocketTask(with: req)
        ws = t
        t.resume()
        try await t.send(.string(String(decoding: try JSON.object(["type": "webrtc/offer", "value": .string(offer)]).data(), as: UTF8.self)))
        Task {
            while self.ws === t, let m = try? await t.receive() {
                guard case .string(let s) = m, let j = try? JSON.from(data: Data(s.utf8)) else { continue }
                switch j["type"]?.string {
                case "webrtc/answer": if let sdp = j["value"]?.string { onAnswer(sdp) }
                case "webrtc/candidate":
                    if let c = j["value"]?.string, !c.isEmpty { onCandidate(RTCIceCandidate(sdp: c, sdpMLineIndex: 0, sdpMid: "0")) }
                case "error": onError(j["value"]?.string ?? "go2rtc error")
                default: break
                }
            }
        }
    }

    func send(_ candidate: RTCIceCandidate) {
        guard let ws, let d = try? JSON.object(["type": "webrtc/candidate", "value": .string(candidate.sdp)]).data() else { return }
        ws.send(.string(String(decoding: d, as: UTF8.self))) { _ in }
    }

    func close() {
        ws?.cancel(with: .goingAway, reason: nil)
        ws = nil
        socket.close()
    }
}

/// One call's picture and sound: a WebRTC peer connection receiving the camera's video and audio, and – once answered
/// (`talk`) – sending the microphone. Ringing connects without it: an intercom still ringing (e.g. Hikvision ISAPI)
/// keeps its audio channel busy, so the talking connection is made only after the answer stopped the ring. The sound stays off until the call is answered (`audioEnabled`): CallKit
/// activates the audio session (`DoorbellCenter`), a kiosk call does it itself.
@MainActor @Observable
final class DoorbellMedia: NSObject {
    enum State: Equatable { case connecting, live, failed(String) }

    private(set) var state: State = .connecting
    private(set) var videoTrack: RTCVideoTrack?
    /// The far end accepts our microphone (this connection may not send it yet: `talking`).
    private(set) var canTalk = false
    /// This connection sends the microphone.
    private(set) var talking = false

    @ObservationIgnored private var pc: RTCPeerConnection?
    @ObservationIgnored private var micTrack: RTCAudioTrack?
    @ObservationIgnored private var signaling: DoorbellSignaling?
    @ObservationIgnored private var delegateProxy: PeerDelegate?

    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    /// WebRTC must not touch the audio session on its own: CallKit owns it during a call.
    static func configureAudio() {
        let s = RTCAudioSession.sharedInstance()
        s.useManualAudio = true
        s.isAudioEnabled = false
    }

    static func iceServers(_ j: JSON?) -> [RTCIceServer] {
        (j?.array ?? []).compactMap { s in
            let urls = s["urls"]?.array?.compactMap(\.string) ?? s["urls"]?.string.map { [$0] } ?? []
            guard !urls.isEmpty else { return nil }
            return RTCIceServer(urlStrings: urls, username: s["username"]?.string, credential: s["credential"]?.string)
        }
    }

    /// Picks the route (`config.go2rtcStream` → go2rtc add-on, else HA's camera WebRTC) and connects.
    func start(_ config: DoorbellConfig, talk: Bool = false) async {
        talking = talk
        do {
            let sig: DoorbellSignaling
            if let stream = config.go2rtcStream {
                let g = Go2RTCSignaling(stream: stream)
                try await g.prepare(camera: config.camera)
                sig = g
            } else if let camera = config.camera {
                let h = HACameraSignaling(camera: camera)
                try await h.prepare()
                sig = h
            } else { throw HAError.server(String(localized: "No camera set for the doorbell.")) }
            signaling = sig
            canTalk = sig.canTalk
            log.notice("doorbell media: \(config.go2rtcStream != nil ? "go2rtc" : "HA camera", privacy: .public), can talk \(sig.canTalk), talk \(talk)")
            try await connect(sig)
        } catch {
            log.error("doorbell media: \(error.localizedDescription, privacy: .public)")
            state = .failed(error.localizedDescription)
            stop()
        }
    }

    private func connect(_ sig: DoorbellSignaling) async throws {
        let cfg = RTCConfiguration()
        cfg.iceServers = sig.iceServers
        cfg.sdpSemantics = .unifiedPlan
        cfg.continualGatheringPolicy = .gatherContinually
        let proxy = PeerDelegate(owner: self)
        delegateProxy = proxy
        guard let pc = Self.factory.peerConnection(with: cfg, constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
                                                   delegate: proxy) else { throw HAError.server("WebRTC") }
        self.pc = pc
        let video = RTCRtpTransceiverInit()
        video.direction = .recvOnly
        pc.addTransceiver(of: .video, init: video)
        let audio = RTCRtpTransceiverInit()
        if canTalk && talking {
            audio.direction = .sendRecv
            let track = Self.factory.audioTrack(with: Self.factory.audioSource(with: nil), trackId: "mic")
            track.isEnabled = false
            micTrack = track
            audio.streamIds = ["doorbell"]
            pc.addTransceiver(with: track, init: audio)
        } else {
            audio.direction = .recvOnly
            pc.addTransceiver(of: .audio, init: audio)
        }
        let offer = try await pc.offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        try await pc.setLocalDescription(offer)
        try await sig.start(offer: offer.sdp, onAnswer: { [weak self] sdp in
            Task { @MainActor in
                do { try await self?.pc?.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) }
                catch { self?.state = .failed(error.localizedDescription) }
            }
        }, onCandidate: { [weak self] c in
            Task { @MainActor in try? await self?.pc?.add(c) }
        }, onError: { [weak self] m in
            Task { @MainActor in self?.state = .failed(m) }
        })
    }

    /// Microphone on / off (answered and not muted).
    func setTalking(_ on: Bool) { micTrack?.isEnabled = on && canTalk }

    func stop() {
        micTrack?.isEnabled = false
        pc?.close()
        pc = nil
        signaling?.close()
        signaling = nil
        videoTrack = nil
    }

    #if DEBUG
    /// Catalog stories: no connection, just what the screen shows.
    static func preview(canTalk: Bool, state: State = .connecting) -> DoorbellMedia {
        let m = DoorbellMedia()
        m.canTalk = canTalk
        m.state = state
        return m
    }
    #endif

    fileprivate func candidate(_ c: RTCIceCandidate) { signaling?.send(c) }
    fileprivate func receiver(_ r: RTCRtpReceiver) {
        if let v = r.track as? RTCVideoTrack { videoTrack = v }
    }
    fileprivate func ice(_ s: RTCIceConnectionState) {
        log.notice("doorbell media: ice \(s.rawValue)")
        switch s {
        case .connected, .completed: state = .live
        case .failed: state = .failed(String(localized: "Couldn't connect to the camera."))
        default: break
        }
    }
}

/// RTCPeerConnection's delegate runs on WebRTC's own thread: hop to the main actor.
private final class PeerDelegate: NSObject, RTCPeerConnectionDelegate, @unchecked Sendable {
    weak var owner: DoorbellMedia?
    init(owner: DoorbellMedia) { self.owner = owner }

    func peerConnection(_: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        Task { @MainActor in owner?.candidate(candidate) }
    }
    func peerConnection(_: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams _: [RTCMediaStream]) {
        Task { @MainActor in owner?.receiver(rtpReceiver) }
    }
    func peerConnection(_: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in owner?.ice(newState) }
    }
    func peerConnection(_: RTCPeerConnection, didChange _: RTCSignalingState) {}
    func peerConnection(_: RTCPeerConnection, didAdd _: RTCMediaStream) {}
    func peerConnection(_: RTCPeerConnection, didRemove _: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_: RTCPeerConnection) {}
    func peerConnection(_: RTCPeerConnection, didChange _: RTCIceGatheringState) {}
    func peerConnection(_: RTCPeerConnection, didRemove _: [RTCIceCandidate]) {}
    func peerConnection(_: RTCPeerConnection, didOpen _: RTCDataChannel) {}
}
