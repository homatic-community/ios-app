import AVFoundation
@preconcurrency import CallKit
import Foundation
import UIKit
import UserNotifications
import os
@preconcurrency import WebRTC

private let log = Logger(subsystem: "com.istvanmakary.homatic", category: "doorbell")

/// One ring at the door, from the first ring to hanging up. `id`: the ring's own id (the signal's timestamp), so the same
/// ring seen twice – over the socket and as a VoIP push – is one call.
@MainActor @Observable
final class DoorbellCall: Identifiable {
    enum Phase: Equatable { case ringing, active, ended }
    enum Unlock: Equatable { case idle, busy, done, failed(String) }

    let id: String
    let uuid: UUID
    let config: DoorbellConfig
    /// Shown through CallKit (phones); a kiosk rings and shows it by itself.
    let viaCallKit: Bool
    let started: Date
    /// Profile → Doorbell → Test ring: rings only here, never presses the intercom's answer / hang-up buttons.
    var isTest: Bool { id.hasPrefix("test-") }
    var phase: Phase = .ringing
    var muted = false
    /// Answered, but the microphone doesn't reach the door yet (the intercom is letting go, the talking connection is
    /// being made): the screen says so, otherwise the first words are lost.
    var micConnecting = false
    var speaker = true
    var unlock: Unlock = .idle
    /// The live picture and sound (nil: catalog stories, or no camera).
    var media: DoorbellMedia?

    init(id: String, config: DoorbellConfig, viaCallKit: Bool, started: Date = Date()) {
        self.id = id
        uuid = Self.uuid(for: id)
        self.config = config
        self.viaCallKit = viaCallKit
        self.started = started
    }

    /// The same ring always gets the same CallKit UUID: a second report of it is refused by CallKit, not rung twice.
    static func uuid(for id: String) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        for (i, b) in id.utf8.enumerated() { bytes[i % 16] = bytes[i % 16] &* 31 &+ b }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// The doorbell calls of this device: rings from the app's socket (`DoorbellWatcher`, app open) and from VoIP pushes
/// (`DoorbellVoIP`, app closed or in the background), CallKit on phones, the ring sound on a kiosk, the intercom's
/// answer / hang-up / open buttons. One at a time.
@MainActor @Observable
final class DoorbellCenter: NSObject {
    static let shared = DoorbellCenter()

    /// The call on screen (`DoorbellScreen`), kept a moment after it ended.
    private(set) var call: DoorbellCall?
    /// How long an unanswered ring lasts (unless the doorbell sets its own, `DoorbellConfig.timeout`).
    var ringTimeout: TimeInterval = 45

    @ObservationIgnored private lazy var provider: CXProvider = {
        let c = CXProviderConfiguration()
        c.supportsVideo = true
        c.maximumCallGroups = 1
        c.maximumCallsPerCallGroup = 1
        c.supportedHandleTypes = [.generic]
        c.includesCallsInRecents = false
        c.ringtoneSound = "doorbell.caf"
        let p = CXProvider(configuration: c)
        p.setDelegate(self, queue: nil)
        return p
    }()
    @ObservationIgnored private let callController = CXCallController()
    /// Rings already handled (id → when): the other source of the same ring is ignored.
    @ObservationIgnored private var seen: [String: Date] = [:]
    @ObservationIgnored private var ringer: AVAudioPlayer?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?

    /// Kiosk mode rings on its own screen, without CallKit (no system call banner on a wall).
    private var usesCallKit: Bool { !KioskSettings.isEnabled }

    // MARK: - Ringing

    /// A new ring. `push`: from a VoIP push – CallKit must be told at once (iOS ends an app that doesn't), also when
    /// the ring is a duplicate or already over. `completion`: after CallKit has it (the push handler's completion).
    func ring(_ config: DoorbellConfig, id: String, push: Bool = false, completion: (() -> Void)? = nil) {
        prune()
        let duplicate = seen[id] != nil || call?.id == id
        if duplicate && !push { completion?(); return }
        if duplicate {
            // The socket was first: CallKit refuses the known UUID, the push is satisfied.
            reportIncoming(DoorbellCall(id: id, config: config, viaCallKit: true), completion: completion)
            return
        }
        if let c = call, c.phase != .ended {
            // Another ring while a call is up (the same visitor ringing again): keep the call.
            seen[id] = Date()
            if push { reportIncoming(DoorbellCall(id: id, config: config, viaCallKit: true)) { [weak self] in
                self?.provider.reportCall(with: DoorbellCall.uuid(for: id), endedAt: nil, reason: .answeredElsewhere)
                completion?()
            } } else { completion?() }
            return
        }
        seen[id] = Date()
        let viaCallKit = push || usesCallKit
        let c = DoorbellCall(id: id, config: config, viaCallKit: viaCallKit)
        call = c
        Telemetry.signal("Doorbell.ring", ["source": push ? "push" : "socket", "callkit": String(viaCallKit)])
        log.notice("doorbell: ring \(id, privacy: .public) (\(push ? "push" : "socket", privacy: .public)), answer \(config.answer ?? "-", privacy: .public), camera \(config.camera ?? "-", privacy: .public), go2rtc \(config.go2rtcStream ?? "-", privacy: .public)")
        if viaCallKit { reportIncoming(c, completion: completion) } else {
            startRinger()
            completion?()
        }
        if config.camera != nil || config.go2rtcStream != nil {
            let m = DoorbellMedia()
            c.media = m
            Task { await m.start(config) }
        }
        watchRing(c)
    }

    private func reportIncoming(_ c: DoorbellCall, completion: (() -> Void)? = nil) {
        let u = CXCallUpdate()
        u.remoteHandle = CXHandle(type: .generic, value: c.config.name)
        u.localizedCallerName = c.config.name
        u.hasVideo = true
        u.supportsHolding = false
        u.supportsGrouping = false
        u.supportsUngrouping = false
        u.supportsDTMF = false
        provider.reportNewIncomingCall(with: c.uuid, update: u) { error in
            if let error { log.notice("CallKit refused the call: \(error.localizedDescription, privacy: .public)") }
            completion?()
        }
    }

    /// The signal changed while the app is open (`DoorbellWatcher`): the intercom stopped ringing (answered on the
    /// indoor station, or dismissed) ends a call that is still ringing here.
    func signalChanged(_ state: String, signal: String) {
        guard let c = call, c.phase == .ringing, c.config.signal == signal, c.config.isOver(state) else { return }
        end(c, reason: .answeredElsewhere)
    }

    /// Timeout, and – without the app's socket (background, VoIP) – polling the signal for the end of the ring.
    private func watchRing(_ c: DoorbellCall) {
        watch?.cancel()
        watch = Task { [weak self] in
            let deadline = c.started.addingTimeInterval(c.config.timeout.map(TimeInterval.init) ?? self?.ringTimeout ?? 45)
            while !Task.isCancelled, c.phase == .ringing, Date() < deadline {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, c.phase == .ringing else { return }
                if UIApplication.shared.applicationState != .active, c.config.hasEndSignal,
                   let s = try? await HAQuickClient.state(c.config.signal)?.state {
                    self?.signalChanged(s, signal: c.config.signal)
                }
            }
            guard !Task.isCancelled, c.phase == .ringing else { return }
            self?.end(c, reason: .unanswered)
        }
    }

    // MARK: - User actions (call screen, CallKit)

    func answer() {
        guard let c = call, c.phase == .ringing else { return }
        if c.viaCallKit {
            request(CXAnswerCallAction(call: c.uuid))
        } else {
            activateKioskAudio()
            performAnswer(c)
        }
    }

    /// Declining only stops it here – the other devices and the indoor station keep ringing.
    func decline() {
        guard let c = call else { return }
        if c.viaCallKit, c.phase != .ended { request(CXEndCallAction(call: c.uuid)) } else { end(c, reason: .declinedElsewhere) }
    }

    func hangUp() { decline() }

    func setMuted(_ on: Bool) {
        guard let c = call else { return }
        if c.viaCallKit { request(CXSetMutedCallAction(call: c.uuid, muted: on)) } else { applyMute(c, on) }
    }

    func setSpeaker(_ on: Bool) {
        call?.speaker = on
        applySpeaker()
    }

    /// The speaker choice onto the current route. WebRTC reconfigures the session when the talking connection starts,
    /// which drops an earlier override (the button said speaker, the sound came from the earpiece). Headphones and
    /// Bluetooth are left alone.
    private func applySpeaker() {
        guard let c = call, c.phase == .active else { return }
        let s = AVAudioSession.sharedInstance()
        let outputs = s.currentRoute.outputs.map(\.portType)
        if c.speaker, !outputs.contains(where: { [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .carAudio].contains($0) }) {
            if !outputs.contains(.builtInSpeaker) { try? s.overrideOutputAudioPort(.speaker) }
        } else if !c.speaker, outputs.contains(.builtInSpeaker) {
            try? s.overrideOutputAudioPort(.none)
        }
    }

    /// Re-applies the speaker choice whenever iOS or WebRTC moves the sound.
    private func watchRoute() {
        guard routeObserver == nil else { return }
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySpeaker() }
        }
    }

    /// Opens the door; a call still ringing counts as answered (the visitor gets in, nobody needs to talk), and the
    /// call ends a few seconds later.
    func unlockDoor() {
        guard let c = call, c.unlock != .busy, let (domain, service) = c.config.unlockService, let entity = c.config.unlock else { return }
        c.unlock = .busy
        Telemetry.signal("Doorbell.unlock")
        Task {
            do {
                try await HAQuickClient.post("api/services/\(domain)/\(service)", ["entity_id": .string(entity)])
                c.unlock = .done
                try? await Task.sleep(for: .seconds(4))
                if c.phase != .ended { self.decline() }
            } catch {
                c.unlock = .failed(error.localizedDescription)
            }
        }
    }

    /// The screen after the end: closes it.
    func dismiss() {
        if let c = call, c.phase != .ended { decline() }
        call = nil
    }

    private func request(_ action: CXAction) {
        let name = String(describing: type(of: action))
        callController.request(CXTransaction(action: action)) { error in
            if let error { log.error("CallKit \(name, privacy: .public): \(error.localizedDescription, privacy: .public)") }
        }
    }

    // MARK: - Call flow

    private func performAnswer(_ c: DoorbellCall) {
        guard c.phase == .ringing else { return }
        stopRinger()
        c.phase = .active
        watch?.cancel()
        watchRoute()
        Telemetry.signal("Doorbell.answer", ["callkit": String(c.viaCallKit)])
        log.notice("doorbell: answered, pressing \(c.isTest ? "nothing (test)" : c.config.answer ?? "-", privacy: .public)")
        if !c.isTest {
            press(c.config.answer)
            if c.config.hangUpOnAnswer == true, let hangup = c.config.hangup {
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    log.notice("doorbell: releasing the intercom, pressing \(hangup, privacy: .public)")
                    press(hangup)
                }
            }
        }
        Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            log.notice("doorbell: microphone \(allowed ? "allowed" : "not allowed", privacy: .public)")
            await connectTalk(c)
            applyMute(c, c.muted || !allowed)
            applySpeaker()
        }
    }

    /// After the answer: once the intercom stopped ringing (its audio channel is free then), a new connection that
    /// also sends the microphone replaces the ringing one. Without a talk path the ringing one stays.
    private func connectTalk(_ c: DoorbellCall) async {
        guard let old = c.media, old.canTalk || c.config.go2rtcStream != nil else { return }
        c.micConnecting = true
        defer { c.micConnecting = false }
        if c.config.hasEndSignal, !c.isTest {
            for _ in 0..<15 {
                guard c.phase == .active else { return }
                if let s = try? await HAQuickClient.state(c.config.signal)?.state, c.config.isOver(s) { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        guard c.phase == .active else { return }
        log.notice("doorbell: connecting with the microphone")
        let m = DoorbellMedia()
        await m.start(c.config, talk: true)
        guard c.phase == .active else { m.stop(); return }
        old.stop()
        c.media = m
        // Until the connection is up (ICE), nothing reaches the door.
        for _ in 0..<50 where m.state == .connecting && c.phase == .active {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func applyMute(_ c: DoorbellCall, _ on: Bool) {
        c.muted = on
        c.media?.setTalking(c.phase == .active && !on)
    }

    /// Over: from here (declined, hung up), the intercom (answered elsewhere) or the timeout (unanswered).
    private func end(_ c: DoorbellCall, reason: CXCallEndedReason) {
        guard c.phase != .ended else { return }
        let wasActive = c.phase == .active
        c.phase = .ended
        stopRinger()
        watch?.cancel()
        c.media?.stop()
        if wasActive, !c.isTest, c.config.hangUpOnAnswer != true { press(c.config.hangup) }
        if c.viaCallKit, reason != .declinedElsewhere { provider.reportCall(with: c.uuid, endedAt: nil, reason: reason) }
        if reason == .unanswered { Task { await notifyMissed(c) } }
        if !c.viaCallKit { deactivateKioskAudio() }
        // The screen stays a moment ("Call ended"), unless the user closed it.
        Task {
            try? await Task.sleep(for: .seconds(wasActive ? 1.5 : 0.8))
            if call === c { call = nil }
        }
    }

    private func press(_ button: String?) {
        guard let button else { return }
        let domain = DoorbellConfig.domain(button)
        Task {
            do { try await HAQuickClient.post("api/services/\(domain)/press", ["entity_id": .string(button)]) }
            catch { log.error("doorbell \(button, privacy: .public): \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func prune() {
        let cutoff = Date().addingTimeInterval(-600)
        seen = seen.filter { $0.value > cutoff }
    }

    // MARK: - Sound (kiosk)

    private func startRinger() {
        guard ringer == nil, let url = Bundle.main.url(forResource: "doorbell", withExtension: "caf") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let p = try? AVAudioPlayer(contentsOf: url)
        p?.numberOfLoops = -1
        p?.play()
        ringer = p
    }

    private func stopRinger() {
        ringer?.stop()
        ringer = nil
    }

    /// A two-way call: play and record, echo cancelled, on the loudspeaker (the camera picture is being watched).
    nonisolated static func configureCallAudio() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .videoChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        } catch {
            log.error("doorbell audio: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Without CallKit (kiosk) the app sets up the call's audio itself.
    private func activateKioskAudio() {
        let s = AVAudioSession.sharedInstance()
        Self.configureCallAudio()
        try? s.setActive(true)
        RTCAudioSession.sharedInstance().audioSessionDidActivate(s)
        RTCAudioSession.sharedInstance().isAudioEnabled = true
    }

    private func deactivateKioskAudio() {
        let s = AVAudioSession.sharedInstance()
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(s)
        try? s.setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Missed ring

    /// Nobody answered: a notification with the camera's picture, like a missed call.
    private func notifyMissed(_ c: DoorbellCall) async {
        let content = UNMutableNotificationContent()
        content.title = c.config.name
        content.body = String(localized: "Missed doorbell ring")
        content.threadIdentifier = "doorbell"
        if let camera = c.config.camera, let data = try? await HAQuickClient.data("api/camera_proxy/\(camera)") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("doorbell-\(UUID().uuidString).jpg")
            if (try? data.write(to: url)) != nil, let a = try? UNNotificationAttachment(identifier: "snapshot", url: url) {
                content.attachments = [a]
            }
        }
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "doorbell-\(c.id)", content: content, trigger: nil))
    }
}

// MARK: - CallKit

extension DoorbellCenter: CXProviderDelegate {
    nonisolated func providerDidReset(_: CXProvider) {
        MainActor.assumeIsolated { if let c = call { end(c, reason: .failed) } }
    }

    nonisolated func provider(_: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            guard let c = call, c.uuid == action.callUUID else { return action.fail() }
            // Before CallKit activates the session: a camera card may have left it playback-only (`.ambient`), and
            // the call would then play the door but never record the microphone.
            DoorbellCenter.configureCallAudio()
            performAnswer(c)
            action.fulfill()
        }
    }

    nonisolated func provider(_: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            if let c = call, c.uuid == action.callUUID { end(c, reason: .declinedElsewhere) }
            action.fulfill()
        }
    }

    nonisolated func provider(_: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated {
            if let c = call, c.uuid == action.callUUID { applyMute(c, action.isMuted) }
            action.fulfill()
        }
    }

    nonisolated func provider(_: CXProvider, didActivate audioSession: AVAudioSession) {
        log.notice("doorbell audio: activated, category \(audioSession.category.rawValue, privacy: .public), mode \(audioSession.mode.rawValue, privacy: .public), input \(audioSession.isInputAvailable)")
        RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
        RTCAudioSession.sharedInstance().isAudioEnabled = true
        try? audioSession.overrideOutputAudioPort(.speaker)
    }

    nonisolated func provider(_: CXProvider, didDeactivate audioSession: AVAudioSession) {
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
    }
}
