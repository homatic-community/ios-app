import SwiftUI

/// Interactive primitives. Inputs are native-owned like `PluginToggle`: the control follows the finger at once, the
/// plugin hears the callback and sends the real value back; without a confirming value in 5 s it falls back.

private extension PluginNode {
    func cb(_ k: String) -> Int? { props[k]?["$cb"]?.int }
    var isDisabled: Bool { props["disabled"]?.bool == true }
    var a11y: String? { props["accessibilityLabel"]?.string }
}

// MARK: - Pressable / Swipe

struct PluginPressable<Content: View>: View {
    let node: PluginNode
    let dispatch: PluginDispatch?
    @ViewBuilder let content: Content
    @State private var size: CGSize = .zero
    /// Finger down (onPressStart / onPressEnd): a long press gesture that never completes, so it tracks the touch
    /// without taking it from taps, long presses or the dashboard's scrolling (moving the finger ends it).
    @GestureState private var touching = false
    @State private var pressBegan: Date?
    @State private var lastDrag = Date.distantPast

    /// A hold this long is a long press, not a tap (the same as `onLongPress`).
    static var longPress: Double { 0.45 }

    var body: some View {
        let off = node.isDisabled || dispatch == nil
        let press = node.cb("onPress"), long = node.cb("onLongPress"), double = node.cb("onDoubleTap"), loc = node.cb("onTapLocation")
        let start = node.cb("onPressStart"), end = node.cb("onPressEnd"), drag = node.cb("onDragLocation")
        content
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .gesture(TapGesture(count: 2).onEnded { if !off, let double { send(double, [:]) } }, isEnabled: !off && double != nil)
            .onTapGesture(coordinateSpace: .local) { p in
                guard !off else { return }
                // Hold-to-repeat: a press that already ran as a hold (start … end) isn't also a tap.
                if start != nil || end != nil, let began = pressBegan, Date().timeIntervalSince(began) >= Self.longPress { return }
                if let press { send(press, [:]) }
                if let loc, size.width > 0, size.height > 0 {
                    send(loc, ["x": .number(Self.unit(p.x / size.width)), "y": .number(Self.unit(p.y / size.height))])
                }
            }
            .onLongPressGesture(minimumDuration: Self.longPress) {
                guard !off, let long else { return }
                Actions.haptic()
                send(long, [:])
            }
            .simultaneousGesture(LongPressGesture(minimumDuration: 86_400, maximumDistance: 24).updating($touching) { v, s, _ in s = v },
                                 isEnabled: !off && (start != nil || end != nil))
            .onChange(of: touching) {
                if touching {
                    pressBegan = Date()
                    if let start { send(start, [:]) }
                } else if let end {
                    send(end, [:])
                }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { g in
                guard !off, let drag, size.width > 0, size.height > 0, g.translation != .zero else { return }
                // ~30 per second while dragging; the release always goes out.
                guard Date().timeIntervalSince(lastDrag) >= 0.033 else { return }
                lastDrag = Date()
                send(drag, Self.point(g.location, size, phase: "changed"))
            }.onEnded { g in
                guard !off, let drag, size.width > 0, size.height > 0 else { return }
                lastDrag = .distantPast
                send(drag, Self.point(g.location, size, phase: "ended"))
            }, isEnabled: !off && drag != nil)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(press != nil ? .isButton : [])
            .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
            .opacity(node.isDisabled ? 0.5 : 1)
    }

    private func send(_ cb: Int, _ payload: JSON) { dispatch?.send(cb, payload) }

    /// 0…1, rounded to 4 decimals.
    static func unit(_ v: CGFloat) -> Double { (min(1, max(0, Double(v))) * 10_000).rounded() / 10_000 }

    /// `onDragLocation`: 0–1 from the top-left corner, past the edges while the finger is outside (clamped to −1…2).
    static func point(_ p: CGPoint, _ size: CGSize, phase: String) -> JSON {
        func f(_ v: CGFloat) -> JSON { .number((min(2, max(-1, Double(v))) * 10_000).rounded() / 10_000) }
        return ["x": f(p.x / size.width), "y": f(p.y / size.height), "phase": .string(phase)]
    }
}

struct PluginSwipe<Content: View>: View {
    let node: PluginNode
    let dispatch: PluginDispatch?
    @ViewBuilder let content: Content

    var body: some View {
        let off = node.isDisabled || dispatch == nil
        content
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 24).onEnded { v in
                guard !off, let cb = node.cb("onSwipe") else { return }
                let dx = v.translation.width, dy = v.translation.height
                let dir = abs(dx) > abs(dy) ? (dx > 0 ? "right" : "left") : (dy > 0 ? "down" : "up")
                Actions.selection()
                dispatch?.send(cb, ["direction": .string(dir)])
            })
            .onTapGesture {
                guard !off, let cb = node.cb("onPress") else { return }
                dispatch?.send(cb, [:])
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
            .accessibilityActions {
                if let cb = node.cb("onSwipe"), !off {
                    ForEach(["up", "down", "left", "right"], id: \.self) { d in
                        Button(d) { dispatch?.send(cb, ["direction": .string(d)]) }
                    }
                }
            }
            .opacity(node.isDisabled ? 0.5 : 1)
    }
}

// MARK: - Pager

/// `Pager`: a paging ScrollView over the children. The scroll view owns the drag, the snap and the slide; a drag that
/// settles on another page reports `onIndexChange`, a changed `index` slides there. As tall as the page(s) on screen.
struct PluginPager: View {
    let node: PluginNode
    let tree: PluginTree
    let dispatch: PluginDispatch?
    /// The scroll position in slots; with `loop` slot 0 is a copy of the last page and slot count+1 of the first.
    @State private var slot: Int?
    @State private var heights: [Int: CGFloat] = [:]

    init(node: PluginNode, tree: PluginTree, dispatch: PluginDispatch?) {
        self.node = node
        self.tree = tree
        self.dispatch = dispatch
        _slot = State(initialValue: Self.slot(of: Self.index(node), looping: Self.looping(node)))
    }

    private static func per(_ n: PluginNode) -> Int { min(max(Int(n.props["pagesVisible"]?.double ?? 1), 1), 6) }
    private static func looping(_ n: PluginNode) -> Bool { n.props["loop"]?.bool == true && per(n) == 1 && n.children.count > 1 }
    private static func index(_ n: PluginNode) -> Int {
        min(max(Int(n.props["index"]?.double ?? 0), 0), max(n.children.count - per(n), 0))
    }
    private static func slot(of page: Int, looping: Bool) -> Int { looping ? page + 1 : page }

    private var count: Int { node.children.count }
    private var per: Int { Self.per(node) }
    private var looping: Bool { Self.looping(node) }
    private var index: Int { Self.index(node) }
    private var vertical: Bool { node.props["axis"]?.string == "vertical" }
    private var spacing: CGFloat { CGFloat(node.props["spacing"]?.double ?? 0) }
    private var off: Bool { node.isDisabled || dispatch == nil }
    private var slots: Range<Int> { 0..<(looping ? count + 2 : count) }
    private func page(_ s: Int) -> Int { looping ? (s - 1 + count) % count : min(max(s, 0), max(count - per, 0)) }

    var body: some View {
        let current = page(slot ?? Self.slot(of: index, looping: looping))
        let onScreen = current..<min(current + per, count)
        let known = onScreen.compactMap { heights[$0] }
        let height = !known.isEmpty && known.count == onScreen.count ? known.max() : nil
        ScrollView(vertical ? .vertical : .horizontal) {
            if vertical {
                LazyVStack(spacing: spacing) { pages }.scrollTargetLayout()
            } else {
                LazyHStack(alignment: .top, spacing: spacing) { pages }.scrollTargetLayout()
            }
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
        .scrollPosition(id: $slot)
        .scrollDisabled(off || count < 2)
        .frame(height: height)
        .animation(.snappy, value: height)
        .onScrollPhaseChange { _, phase in if phase == .idle { settled() } }
        .onChange(of: index) { _, i in
            guard page(slot ?? 0) != i else { return }
            withAnimation(.snappy) { slot = Self.slot(of: i, looping: looping) }
        }
        .onChange(of: count) { slot = Self.slot(of: index, looping: looping) }
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .opacity(node.isDisabled ? 0.5 : 1)
    }

    private var pages: some View {
        ForEach(slots, id: \.self) { s in
            Group {
                if let c = tree.node(node.children[looping ? (s - 1 + count) % count : s]) { PluginNodeView(node: c, tree: tree) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .containerRelativeFrame(.horizontal, count: vertical ? 1 : per, span: 1, spacing: spacing, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[page(s)] = $0 }
            .id(s)
        }
    }

    private func settled() {
        guard let s = slot else { return }
        // Landed on a loop copy: continue on the real page without a visible jump.
        if looping && (s == 0 || s == count + 1) {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { slot = Self.slot(of: page(s), looping: true) }
        }
        let p = page(s)
        guard p != index, !off, let cb = node.cb("onIndexChange") else { return }
        Actions.selection()
        dispatch?.send(cb, ["index": .number(Double(p))])
    }
}

// MARK: - Slider

struct PluginSlider: View {
    let node: PluginNode
    let dispatch: PluginDispatch?
    @State private var local: Double?
    @State private var size: CGSize = .zero
    @State private var lastSent = Date.distantPast
    @State private var dragging = false

    private var lo: Double { node.props["min"]?.double ?? 0 }
    private var hi: Double { max(node.props["max"]?.double ?? 1, lo + 1e-9) }
    private var vertical: Bool { node.props["orientation"]?.string == "vertical" }
    private var thickness: CGFloat { CGFloat(node.props["thickness"]?.double ?? (hasThumb ? 6 : 8)) }
    /// `thumb: false` (SDK 0.2.1): a fill bar without a knob; the whole bar follows the finger.
    private var hasThumb: Bool { node.props["thumb"]?.bool != false }
    private var coloredTrack: Bool { (node.props["trackStyle"]?.string ?? "plain") != "plain" }

    var body: some View {
        let value = node.props["value"]?.double ?? lo
        let v = min(hi, max(lo, local ?? value))
        let f = (v - lo) / (hi - lo)
        let off = node.isDisabled || dispatch == nil
        let thumb = hasThumb ? max(thickness + 10, 22) : thickness
        ZStack(alignment: vertical ? .bottom : .leading) {
            if hasThumb {
                track(Capsule())
                if !coloredTrack {
                    Capsule().fill(PluginColors.color(node.props["color"]) ?? Theme.accent)
                        .frame(width: vertical ? thickness : max(thickness, size.width * f), height: vertical ? max(thickness, size.height * f) : thickness)
                }
                Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .frame(width: thumb, height: thumb)
                    .offset(x: vertical ? 0 : (size.width - thumb) * f, y: vertical ? -(size.height - thumb) * f : 0)
            } else {
                fillBar(f)
            }
        }
        .frame(width: vertical ? thumb : nil, height: vertical ? nil : thumb)
        .frame(maxWidth: vertical ? nil : .infinity, maxHeight: vertical ? .infinity : nil)
        .frame(minHeight: vertical ? 120 : nil)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            guard !off else { return }
            let frac = vertical ? 1 - g.location.y / max(size.height, 1) : g.location.x / max(size.width, 1)
            let nv = snap(lo + Double(min(1, max(0, frac))) * (hi - lo))
            if !dragging { dragging = true; Actions.selection() }
            guard nv != local else { return }
            local = nv
            // Throttled while dragging (~8/s).
            if Date().timeIntervalSince(lastSent) > 0.12, let cb = node.cb("onChange") {
                lastSent = Date()
                dispatch?.send(cb, ["value": .number(nv)])
            }
        }.onEnded { _ in
            guard !off, let v = local else { dragging = false; return }
            dragging = false
            if let cb = node.cb("onChange") { dispatch?.send(cb, ["value": .number(v)]) }
            if let cb = node.cb("onEnd") { dispatch?.send(cb, ["value": .number(v)]) }
        })
        .opacity(node.isDisabled ? 0.5 : 1)
        .onChange(of: value) { if !dragging { local = nil } }
        .task(id: dragging ? nil : local) {
            guard local != nil, !dragging else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled, !dragging { local = nil }
        }
        .accessibilityElement()
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .accessibilityValue(Text(verbatim: Format.numberText(v, raw: "")))
        .accessibilityAdjustableAction { dir in
            guard !off else { return }
            let step = (node.props["step"]?.double).flatMap { $0 > 0 ? $0 : nil } ?? (hi - lo) / 20
            let nv = snap(min(hi, max(lo, v + (dir == .increment ? step : -step))))
            local = nv
            if let cb = node.cb("onChange") { dispatch?.send(cb, ["value": .number(nv)]) }
            if let cb = node.cb("onEnd") { dispatch?.send(cb, ["value": .number(nv)]) }
        }
    }

    private func snap(_ v: Double) -> Double {
        guard let step = node.props["step"]?.double, step > 0 else { return (v * 1e6).rounded() / 1e6 }
        let s = lo + ((v - lo) / step).rounded() * step
        return (min(hi, max(lo, s)) * 1e6).rounded() / 1e6
    }

    /// The knob-less bar: the plain track with the value part filled, or a coloured track with the rest dimmed
    /// (like the SDK storybook's `hm-fillslider`).
    @ViewBuilder private func fillBar(_ f: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(12, thickness / 2), style: .continuous)
        let part = CGFloat(coloredTrack ? 1 - f : f)
        ZStack(alignment: coloredTrack ? (vertical ? .top : .trailing) : (vertical ? .bottom : .leading)) {
            track(shape)
            Rectangle()
                .fill(coloredTrack ? AnyShapeStyle(Color.black.opacity(0.45)) : AnyShapeStyle(PluginColors.color(node.props["color"]) ?? Theme.accent))
                .frame(width: vertical ? nil : size.width * part, height: vertical ? size.height * part : nil)
        }
        .frame(maxWidth: vertical ? thickness : .infinity, maxHeight: vertical ? .infinity : thickness)
        .clipShape(shape)
    }

    @ViewBuilder private func track<S: Shape>(_ shape: S) -> some View {
        let start: UnitPoint = vertical ? .bottom : .leading, end: UnitPoint = vertical ? .top : .trailing
        Group {
            switch node.props["trackStyle"]?.string {
            case "colorTemperature":
                shape.fill(LinearGradient(colors: [Color(red: 1, green: 0.62, blue: 0.3), .white, Color(red: 0.75, green: 0.85, blue: 1)],
                                          startPoint: start, endPoint: end))
            case "hue":
                shape.fill(LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { Color(hue: $0, saturation: 1, brightness: 1) },
                                          startPoint: start, endPoint: end))
            case "brightness":
                shape.fill(LinearGradient(colors: [.black.opacity(0.8), PluginColors.color(node.props["color"]) ?? .yellow],
                                          startPoint: start, endPoint: end))
            case "gradient":
                let colors = (node.props["gradient"]?.array ?? []).compactMap { PluginColors.color($0) }
                shape.fill(LinearGradient(colors: colors.count >= 2 ? colors : [.gray, Theme.accent], startPoint: start, endPoint: end))
            default:
                shape.fill(.primary.opacity(0.12))
            }
        }
        .frame(width: vertical ? thickness : nil, height: vertical ? nil : thickness)
    }
}

// MARK: - Picker

struct PluginPicker: View {
    let node: PluginNode
    let dispatch: PluginDispatch?
    @State private var local: String?

    struct Option: Hashable { let value: String; let label: String; let icon: String? }

    private var options: [Option] {
        (node.props["options"]?.array ?? []).compactMap { o in
            guard let v = o["value"]?.string, let l = o["label"]?.string else { return nil }
            return Option(value: v, label: PluginText.sanitize(l, max: 64, keepNewlines: false), icon: o["icon"]?.string)
        }
    }

    var body: some View {
        let value = node.props["value"]?.string ?? ""
        let opts = options
        let binding = Binding<String>(get: { local ?? value }, set: { v in
            local = v
            Actions.selection()
            if let cb = node.cb("onChange") { dispatch?.send(cb, ["value": .string(v)]) }
        })
        let picker = Picker(selection: binding) {
            ForEach(opts, id: \.value) { o in
                if let icon = o.icon {
                    Label { Text(verbatim: o.label) } icon: { Image(uiImage: MDIIcons.image(icon)) }.tag(o.value)
                } else {
                    Text(verbatim: o.label).tag(o.value)
                }
            }
        } label: {
            Text(verbatim: node.a11y ?? "")
        }
        .disabled(node.isDisabled || dispatch == nil)
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .onChange(of: value) { local = nil }
        .task(id: local) {
            guard local != nil else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { local = nil }
        }
        switch node.props["style"]?.string {
        case "segmented": picker.pickerStyle(.segmented)
        case "wheel": picker.pickerStyle(.wheel).frame(maxHeight: 150)
        // Its own width, like a web <select>: squeezed beside a label, the menu button wraps its value mid-word.
        default: picker.pickerStyle(.menu).labelsHidden().tint(Theme.accent).fixedSize(horizontal: true, vertical: false)
        }
    }
}

// MARK: - DatePicker

struct PluginDatePicker: View {
    let node: PluginNode
    let dispatch: PluginDispatch?
    @State private var local: Date?

    private var mode: String { node.props["mode"]?.string ?? "datetime" }

    var body: some View {
        let value = node.props["value"]?.string ?? ""
        let current = Self.parse(value, mode: mode) ?? Date.current
        let binding = Binding<Date>(get: { local ?? current }, set: { d in
            local = d
            if let cb = node.cb("onChange") { dispatch?.send(cb, ["value": .string(Self.format(d, mode: mode))]) }
        })
        let components: DatePickerComponents = mode == "time" ? .hourAndMinute : mode == "date" ? .date : [.date, .hourAndMinute]
        let picker = DatePicker(selection: binding, displayedComponents: components) { Text(verbatim: node.a11y ?? "") }
            .labelsHidden()
            .tint(Theme.accent)
            .disabled(node.isDisabled || dispatch == nil)
            .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
            .onChange(of: value) { local = nil }
            .task(id: local) {
                guard local != nil else { return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled { local = nil }
            }
        switch node.props["style"]?.string {
        case "wheel": picker.datePickerStyle(.wheel)
        case "graphical": picker.datePickerStyle(.graphical)
        // A compact picker can't shrink: in a row too narrow for it, it's cut to its share (like the web's input).
        default: picker.datePickerStyle(.compact).frame(minWidth: 0, alignment: .leading).clipped()
        }
    }

    /// Local wall-clock strings: `HH:MM[:SS]`, `YYYY-MM-DD`, `YYYY-MM-DDTHH:MM[:SS]`.
    static func parse(_ s: String, mode: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd", "HH:mm:ss", "HH:mm"] {
            f.dateFormat = fmt
            guard let d = f.date(from: s) else { continue }
            if fmt.hasPrefix("HH") {
                // A time alone: today at that time.
                let c = Calendar.current.dateComponents([.hour, .minute, .second], from: d)
                return Calendar.current.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0, of: Date.current)
            }
            return d
        }
        return nil
    }

    static func format(_ d: Date, mode: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = mode == "time" ? "HH:mm" : mode == "date" ? "yyyy-MM-dd" : "yyyy-MM-dd'T'HH:mm"
        return f.string(from: d)
    }
}

// MARK: - TextField

struct PluginTextField: View {
    let node: PluginNode
    let dispatch: PluginDispatch?
    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var pending: Task<Void, Never>?

    var body: some View {
        let value = node.props["value"]?.string ?? ""
        let placeholder = node.props["placeholder"]?.string ?? ""
        let keyboard = node.props["keyboard"]?.string ?? "text"
        Group {
            if keyboard == "pin" {
                SecureField(text: $text) { Text(verbatim: placeholder) }.keyboardType(.numberPad).textContentType(.oneTimeCode)
            } else {
                TextField(text: $text) { Text(verbatim: placeholder) }.keyboardType(keyboard == "number" ? .decimalPad : .default)
            }
        }
        .focused($focused)
        .textFieldStyle(.roundedBorder)
        .autocorrectionDisabled(keyboard != "text")
        .textInputAutocapitalization(keyboard == "text" ? .sentences : .never)
        .submitLabel(.done)
        .disabled(node.isDisabled || dispatch == nil)
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: placeholder))
        .onAppear { text = value }
        // The plugin's value wins while the field isn't being edited.
        .onChange(of: value) { if !focused { text = value } }
        .onChange(of: focused) { if !focused, text != value { send("onChange") } }
        .onChange(of: text) {
            let max = node.props["maxLength"]?.int ?? 1000
            if text.count > max { text = String(text.prefix(max)); return }
            guard focused else { return }
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                if !Task.isCancelled { send("onChange") }
            }
        }
        .onSubmit {
            pending?.cancel()
            send("onChange")
            send("onSubmit")
            // A PIN is handed over once and never kept on screen.
            if keyboard == "pin" { text = "" }
        }
        .toolbar {
            if focused, keyboard != "text" {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { pending?.cancel(); send("onChange"); send("onSubmit"); focused = false; if keyboard == "pin" { text = "" } }
                }
            }
        }
    }

    private func send(_ k: String) {
        guard let cb = node.props[k]?["$cb"]?.int else { return }
        dispatch?.send(cb, ["value": .string(text)])
    }
}

// MARK: - Modal

/// A host sheet with the node's children. It opens only when `presented` turns true right after a user interaction in
/// the card (a plugin can't pop sheets on its own); closing it calls `onDismiss`.
struct PluginModal: View {
    let node: PluginNode
    let tree: PluginTree
    let dispatch: PluginDispatch?
    @Environment(\.pluginContext) private var ctx
    @State private var shown = false

    var body: some View {
        let presented = node.props["presented"]?.bool == true
        Color.clear.frame(width: 0, height: 0)
            .onAppear { if presented, ctx.recentInteraction(), dispatch != nil { shown = true } }
            .onChange(of: presented) {
                if presented { if ctx.recentInteraction(), dispatch != nil { shown = true } } else { shown = false }
            }
            .sheet(isPresented: $shown, onDismiss: {
                if node.props["presented"]?.bool == true, let cb = node.props["onDismiss"]?["$cb"]?.int { dispatch?.send(cb, [:]) }
            }) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(node.children, id: \.self) { id in
                                if let c = tree.node(id) { PluginNodeView(node: c, tree: tree) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                    .navigationTitle(Text(verbatim: node.props["title"]?.string ?? ""))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { shown = false } label: { Image(systemName: "xmark") }.accessibilityLabel(Text("Close"))
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .environment(\.pluginDispatch, dispatch)
                .environment(\.pluginContext, ctx)
            }
            .accessibilityHidden(true)
    }
}
