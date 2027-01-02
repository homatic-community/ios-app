import SwiftUI
@preconcurrency import WebRTC

/// The doorbell call over everything (also the kiosk's screen saver): the camera live, answer / decline while it rings,
/// mute / speaker / hang up while talking, and opening the door any time.
struct DoorbellScreen: View {
    let call: DoorbellCall
    var center: DoorbellCenter = .shared
    /// Catalog stories: a fixed clock for the call's duration.
    var now: Date?
    @Environment(HAStore.self) private var store
    @State private var confirmUnlock = false

    var body: some View {
        ZStack {
            // The whole picture (a doorbell's wide frame cropped to a portrait phone loses the sides); pinch or double-tap
            // to zoom, drag to pan. Sized by the screen, never by the picture.
            Color.black
                .overlay { ZoomablePicture { picture } }
                .clipped()
                .ignoresSafeArea()
            LinearGradient(colors: [.black.opacity(0.75), .clear, .clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                header
                Spacer()
                if case .failed(let m) = call.unlock {
                    Text(m).font(.footnote).foregroundStyle(.white).padding(8)
                        .background(.red.opacity(0.8), in: Capsule()).padding(.bottom, 12)
                }
                controls
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .confirmationDialog("Open the door?", isPresented: $confirmUnlock, titleVisibility: .visible) {
            Button("Open door") { center.unlockDoor() }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Picture

    @ViewBuilder private var picture: some View {
        if let track = call.media?.videoTrack, call.media?.state == .live {
            RTCVideo(track: track)
        } else if let camera = call.config.camera {
            CameraFeed(entityID: camera, contain: true, live: call.media == nil || isMediaFailed)
        } else {
            Image(systemName: "bell.and.waves.left.and.right")
                .font(.system(size: 72)).foregroundStyle(.white.opacity(0.4))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var isMediaFailed: Bool {
        if case .failed = call.media?.state { return true }
        return false
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 6) {
            Text(call.config.name).font(.title.weight(.semibold))
            if call.phase == .active, call.micConnecting {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("Connecting the microphone…")
                }
                .font(.subheadline).foregroundStyle(.white.opacity(0.8))
            } else {
                TimelineView(.periodic(from: call.started, by: 1)) { ctx in
                    Text(status(at: now ?? ctx.date)).font(.subheadline).foregroundStyle(.white.opacity(0.8)).monospacedDigit()
                }
            }
            if call.phase == .active, !call.micConnecting, call.media?.canTalk == false {
                Label("Listening only – this camera can't take your voice", systemImage: "mic.slash")
                    .font(.caption).foregroundStyle(.white.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity)
        .shadow(radius: 6)
    }

    private func status(at now: Date) -> String {
        switch call.phase {
        case .ringing: return String(localized: "Ringing…")
        case .ended: return call.unlock == .done ? String(localized: "Door opened") : String(localized: "Call ended")
        case .active:
            let s = max(0, Int(now.timeIntervalSince(call.started)))
            return String(format: "%d:%02d", s / 60, s % 60)
        }
    }

    // MARK: - Controls

    @ViewBuilder private var controls: some View {
        switch call.phase {
        case .ringing:
            HStack(alignment: .top) {
                RoundAction(title: "Decline", systemImage: "phone.down.fill", tint: .red) { center.decline() }
                Spacer()
                if call.config.unlock != nil { unlockButton }
                Spacer()
                RoundAction(title: "Answer", systemImage: "phone.fill", tint: .green) { center.answer() }
            }
        case .active:
            VStack(spacing: 28) {
                HStack(alignment: .top) {
                    RoundAction(title: call.muted ? "Unmute" : "Mute", systemImage: call.muted ? "mic.slash.fill" : "mic.fill",
                                tint: call.muted ? .white : .white.opacity(0.25), foreground: call.muted ? .black : .white,
                                busy: call.micConnecting) {
                        center.setMuted(!call.muted)
                    }
                    .disabled(call.media?.canTalk != true)
                    Spacer()
                    RoundAction(title: "Speaker", systemImage: "speaker.wave.3.fill",
                                tint: call.speaker ? .white : .white.opacity(0.25), foreground: call.speaker ? .black : .white) {
                        center.setSpeaker(!call.speaker)
                    }
                    Spacer()
                    if call.config.unlock != nil { unlockButton }
                }
                RoundAction(title: "Hang up", systemImage: "phone.down.fill", tint: .red) { center.hangUp() }
            }
        case .ended:
            Button("Done") { center.dismiss() }
                .buttonStyle(.bordered).tint(.white)
        }
    }

    private var unlockButton: some View {
        RoundAction(title: call.unlock == .done ? "Opened" : "Open door", systemImage: call.unlock == .done ? "lock.open.fill" : "key.fill",
                    tint: call.unlock == .done ? .green : .orange, busy: call.unlock == .busy) {
            confirmUnlock = true
        }
        .disabled(call.unlock == .busy || call.unlock == .done)
    }
}

/// A round call button with its title under it.
private struct RoundAction: View {
    let title: LocalizedStringKey
    let systemImage: String
    let tint: Color
    var foreground: Color = .white
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(tint).frame(width: 72, height: 72)
                    if busy { ProgressView().tint(foreground) } else {
                        Image(systemName: systemImage).font(.system(size: 28, weight: .semibold)).foregroundStyle(foreground)
                    }
                }
                Text(title).font(.footnote.weight(.medium))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }
}

/// Pinch to zoom (1–5×), drag to pan while zoomed, double-tap between the whole picture and 2.5×.
private struct ZoomablePicture<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let s = min(5, max(1, scale * pinch))
            content
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(s)
                .offset(clamped(CGSize(width: offset.width + drag.width, height: offset.height + drag.height), scale: s, in: geo.size))
                .contentShape(Rectangle())
                .gesture(MagnifyGesture()
                    .updating($pinch) { v, st, _ in st = v.magnification }
                    .onEnded { v in
                        scale = min(5, max(1, scale * v.magnification))
                        offset = clamped(offset, scale: scale, in: geo.size)
                    })
                .simultaneousGesture(DragGesture()
                    .updating($drag) { v, st, _ in if scale > 1 { st = v.translation } }
                    .onEnded { v in
                        guard scale > 1 else { return }
                        offset = clamped(CGSize(width: offset.width + v.translation.width, height: offset.height + v.translation.height),
                                         scale: scale, in: geo.size)
                    })
                .onTapGesture(count: 2) {
                    withAnimation(.spring(duration: 0.3)) {
                        scale = scale > 1 ? 1 : 2.5
                        offset = .zero
                    }
                }
        }
    }

    /// Keeps the zoomed picture over the screen (no black gap at the edges).
    private func clamped(_ o: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let maxX = size.width * (scale - 1) / 2, maxY = size.height * (scale - 1) / 2
        return CGSize(width: min(maxX, max(-maxX, o.width)), height: min(maxY, max(-maxY, o.height)))
    }
}

/// A WebRTC video track in a Metal view.
private struct RTCVideo: UIViewRepresentable {
    let track: RTCVideoTrack

    final class Coordinator { var track: RTCVideoTrack? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let v = RTCMTLVideoView(frame: .zero)
        v.videoContentMode = .scaleAspectFit
        track.add(v)
        context.coordinator.track = track
        return v
    }

    func updateUIView(_ v: RTCMTLVideoView, context: Context) {
        guard context.coordinator.track !== track else { return }
        context.coordinator.track?.remove(v)
        track.add(v)
        context.coordinator.track = track
    }

    static func dismantleUIView(_ v: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.track?.remove(v)
    }
}

// MARK: - Watching the doorbell (app open)

/// While the app is open: the doorbell signals' changes become rings (`DoorbellCenter.ring`) and ends, the call screen
/// covers everything, and a kiosk wakes and stays awake while it's up. The doorbells come from the Homatic integration
/// when HA has it (asked at every connect), else from this device's own setup.
struct DoorbellWatcher: ViewModifier {
    let kiosk: KioskController
    @Environment(HAStore.self) private var store
    @AppStorage(DoorbellConfig.enabledKey) private var enabled = true
    @State private var center = DoorbellCenter.shared
    @State private var integration = DoorbellIntegration.shared
    /// Bumped when the settings change the setup (UserDefaults has no observation for the stored struct).
    @AppStorage("doorbell_config_version") private var version = 0

    func body(content: Content) -> some View {
        // Read again whenever the settings bump `version` or the integration answers.
        let configs = enabled && version >= 0 ? integration.configs(server: store.credentials.auth.id) : []
        content
            .overlay {
                if let call = center.call {
                    DoorbellScreen(call: call)
                        .transition(.opacity)
                        .task(id: call.id) {
                            // A kiosk: awake and not sent back to the start while the call is up.
                            while !Task.isCancelled {
                                kiosk.activity()
                                try? await Task.sleep(for: .seconds(5))
                            }
                        }
                }
            }
            .animation(.easeInOut(duration: 0.25), value: center.call?.id)
            .background {
                ForEach(configs, id: \.signal) { config in
                    SignalObserver(config: config, entity: store.entity(config.signal))
                }
            }
            .task(id: store.epoch) {
                guard store.epoch > 0 else { return }
                await integration.refresh(store)
            }
    }

    /// The ring's id from the signal's `last_changed` – the same the Homatic integration (and the old
    /// `DoorbellAutomation.idTemplate`) computes.
    static func ringID(_ changed: Date) -> String { String(Int(changed.timeIntervalSince1970)) }
}

/// Observes one entity (kept out of the watcher, so only the signal's changes re-evaluate it).
private struct SignalObserver: View {
    let config: DoorbellConfig
    let entity: EntityModel

    var body: some View {
        Color.clear
            .onChange(of: entity.state) { old, new in
                if config.isRing(new, previous: old) {
                    DoorbellCenter.shared.ring(config, id: DoorbellWatcher.ringID(entity.lastChanged))
                }
                DoorbellCenter.shared.signalChanged(new, signal: config.signal)
            }
    }
}

extension View {
    func doorbell(_ kiosk: KioskController) -> some View { modifier(DoorbellWatcher(kiosk: kiosk)) }
}
