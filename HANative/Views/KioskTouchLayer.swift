import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Kiosk mode's touch watching, on the whole window: SwiftUI has neither a two-finger tap nor an "any touch" hook.
/// Both recognizers let every touch through untouched (`cancelsTouchesInView = false`, never delayed, always
/// simultaneous), so tiles, sliders and sheets work exactly as without them.
struct KioskTouchLayer: UIViewRepresentable {
    let controller: KioskController
    let enabled: Bool

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> WindowView {
        let v = WindowView()
        v.isUserInteractionEnabled = false
        v.onWindow = { [weak coordinator = context.coordinator] w in coordinator?.attach(w) }
        return v
    }

    func updateUIView(_ v: WindowView, context: Context) {
        context.coordinator.enabled = enabled
        context.coordinator.attach(v.window)
    }

    static func dismantleUIView(_ v: WindowView, coordinator: Coordinator) {
        coordinator.detach()
    }

    /// Reports the window it lands in.
    final class WindowView: UIView {
        var onWindow: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindow?(window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let controller: KioskController
        var enabled = false
        private weak var window: UIWindow?
        private lazy var activity = ActivityRecognizer { [weak self] in self?.controller.activity() }
        private lazy var twoFingerTap: UITapGestureRecognizer = {
            let t = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped))
            t.numberOfTouchesRequired = 2
            t.cancelsTouchesInView = false
            t.delaysTouchesEnded = false
            return t
        }()

        init(controller: KioskController) { self.controller = controller }

        func attach(_ w: UIWindow?) {
            guard enabled, let w else { return detach() }
            guard w !== window else { return }
            detach()
            window = w
            for r in [activity, twoFingerTap] as [UIGestureRecognizer] {
                r.delegate = self
                w.addGestureRecognizer(r)
            }
        }

        func detach() {
            window?.removeGestureRecognizer(activity)
            window?.removeGestureRecognizer(twoFingerTap)
            window = nil
        }

        @objc private func twoFingerTapped() {
            Task { await controller.requestChrome() }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }
}

/// Sees every touch begin, then steps aside at once.
final class ActivityRecognizer: UIGestureRecognizer {
    private let onTouch: () -> Void

    init(onTouch: @escaping () -> Void) {
        self.onTouch = onTouch
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch()
        state = .failed
    }

    override func canPrevent(_: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by _: UIGestureRecognizer) -> Bool { false }
}

/// The kiosk's screen saver: black; optionally a big clock and the date, the start dashboard's status line and a few
/// chosen entities – all nudged a little every minute against burn-in. Catches the touch, so the first tap only
/// wakes the screen and never switches anything.
struct KioskScreensaver: View {
    var showsClock = true
    /// The status line's template (`KioskSettings.statusTemplate`); nil: none.
    var statusTemplate: String?
    var entities: [String] = []
    /// Fixed time (stories); nil: live.
    var date: Date?
    let onWake: () -> Void

    var body: some View {
        ZStack {
            Color.black
            if let date { content(date) } else {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in content(ctx.date) }
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture(perform: onWake)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("Wake the screen"))
        .environment(\.colorScheme, .dark)
    }

    private func content(_ d: Date) -> some View {
        VStack(spacing: 0) {
            if showsClock {
                Text(d, format: .dateTime.hour().minute())
                    .font(.system(size: entities.isEmpty ? 120 : 104, weight: .thin, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(d, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.title2.weight(.light))
                    .foregroundStyle(.secondary)
            }
            if let statusTemplate {
                // Always a Text: an empty view wouldn't run the template's subscription task.
                TemplateText(statusTemplate) { s in
                    let line = KioskSettings.statusLine(s)
                    Text((try? AttributedString(markdown: line)) ?? AttributedString(line))
                        .font(.title3.weight(.regular))
                        .multilineTextAlignment(.center)
                        .padding(.top, showsClock && !line.isEmpty ? 14 : 0)
                        .frame(height: line.isEmpty ? 0 : nil)
                }
            }
            if !entities.isEmpty {
                KioskEntityGrid(ids: entities)
                    .padding(.top, showsClock || statusTemplate != nil ? 36 : 0)
            }
        }
        .foregroundStyle(.white.opacity(0.7))
        .padding(.horizontal, 32) // wider than the drift: it never pushes anything off the screen
        .offset(Self.drift(d))
    }

    /// A slow wander through a small grid, one step a minute.
    static func drift(_ d: Date) -> CGSize {
        let minute = Int(d.timeIntervalSince1970 / 60)
        let steps: [CGSize] = [.zero, .init(width: 24, height: -16), .init(width: -20, height: 18), .init(width: 14, height: 30),
                               .init(width: -26, height: -22), .init(width: 30, height: 8), .init(width: -8, height: -30)]
        return steps[minute % steps.count]
    }
}

/// The screen saver's entities: dim glass tiles – icon in the state colour, a big value, the name – centred,
/// as many a row as fit (two on a phone), at most four.
struct KioskEntityGrid: View {
    let ids: [String]
    static let tileWidth: CGFloat = 168
    static let spacing: CGFloat = 14

    var body: some View {
        let perRow = min(ids.count, 4)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: Self.tileWidth), spacing: Self.spacing)],
                  spacing: Self.spacing) {
            ForEach(ids, id: \.self) { KioskEntityTile(id: $0) }
        }
        .frame(maxWidth: CGFloat(perRow) * (Self.tileWidth + Self.spacing))
    }
}

struct KioskEntityTile: View {
    let id: String
    @Environment(HAStore.self) private var store
    @Environment(\.kioskDeviceNames) private var deviceNames

    var body: some View {
        let e = store.entity(id)
        let symbol = Icons.symbol(mdi: nil, entity: e)
        let tint = Format.badgeColor(e, config: nil) ?? .white.opacity(0.6)
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: Icons.weight(symbol, default: .regular)))
                .foregroundStyle(tint)
                .frame(height: 26)
            Text(Format.stateText(e))
                .font(.system(size: 28, weight: .light, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(KioskSettings.entityName(e.name, device: store.registry[id]?.deviceID.flatMap { deviceNames[$0] }))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// The live screen saver: the start dashboard's status line (its config loaded when the screen dims) and the chosen
/// entities.
struct KioskScreensaverLive: View {
    let dashboard: DashboardInfo?
    var showsClock = true
    var showsStatus = true
    var entities: [String] = []
    let onWake: () -> Void
    @Environment(HAStore.self) private var store
    @State private var template: String?
    @State private var deviceNames: [String: String] = [:]

    var body: some View {
        KioskScreensaver(showsClock: showsClock, statusTemplate: showsStatus ? template : nil, entities: entities, onWake: onWake)
            .environment(\.kioskDeviceNames, deviceNames)
            .task(id: entities.isEmpty) {
                if !entities.isEmpty, deviceNames.isEmpty { deviceNames = await KioskSettings.deviceNames(store) }
            }
            .task(id: showsStatus ? dashboard?.id : nil) {
                guard showsStatus, let dashboard, dashboard.kind == .lovelace else { template = nil; return }
                guard let raw = try? await store.dashboardConfig(dashboard.urlPath),
                      let config = try? await DashboardStrategy.resolve(raw, store: store) else { return }
                template = KioskSettings.statusTemplate(config)
            }
    }
}

extension View {
    /// Kiosk mode: the tab bar stays hidden until it is unlocked (`KioskController.chromeVisible`).
    func kioskTabBar(_ kiosk: KioskController) -> some View {
        toolbar(kiosk.hidesChrome ? .hidden : .automatic, for: .tabBar)
    }
}
