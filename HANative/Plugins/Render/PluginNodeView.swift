import SwiftUI
import CoreText

/// Sends a callback (`{"$cb": n}`) back to the plugin. Nil: callbacks are off (cached first paint, error state).
struct PluginDispatch {
    let send: (Int, JSON) -> Void
}

/// What the renderer needs from the card root beyond callbacks: what the card may read (Image), its config
/// (ChildCard) and whether the user just interacted with it (Modal).
struct PluginContext {
    var caps: PluginCapabilities?
    var config: JSON = .null
    /// True right after a user interaction in this card (a callback was dispatched within the last moments).
    var recentInteraction: () -> Bool = { false }
}

private struct PluginDispatchKey: EnvironmentKey { static let defaultValue: PluginDispatch? = nil }
private struct PluginContextKey: EnvironmentKey { static let defaultValue = PluginContext() }
extension EnvironmentValues {
    var pluginDispatch: PluginDispatch? {
        get { self[PluginDispatchKey.self] }
        set { self[PluginDispatchKey.self] = newValue }
    }
    var pluginContext: PluginContext {
        get { self[PluginContextKey.self] }
        set { self[PluginContextKey.self] = newValue }
    }
}

/// A plugin tree's top level, laid out like a VStack.
struct PluginTreeView: View {
    let tree: PluginTree

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(tree.root, id: \.self) { id in
                if let n = tree.node(id) { PluginNodeView(node: n, tree: tree) }
            }
        }
    }
}

/// One primitive → SwiftUI. Plugins can't present anything outside their card except a host sheet (`Modal`, only right
/// after a tap in the card): no links, alerts or overlays.
struct PluginNodeView: View {
    let node: PluginNode
    let tree: PluginTree
    @Environment(\.pluginDispatch) private var dispatch

    var body: some View {
        if node.type == "Modal" {
            PluginModal(node: node, tree: tree, dispatch: dispatch)
        } else {
            // A Spacer only gets what its siblings leave (like the web renderer's fitRows): otherwise SwiftUI splits
            // a row between it and a wrapping Text, which then breaks or cuts at half the width.
            styled(content).layoutPriority(node.type == "Spacer" ? -1 : 0)
        }
    }

    @ViewBuilder private var content: some View {
        switch node.type {
        case "VStack":
            VStack(alignment: hAlign, spacing: cg("spacing")) { children }
        case "HStack":
            HStack(alignment: vAlign, spacing: cg("spacing")) { children }
        case "ZStack":
            ZStack(alignment: PluginStyle.alignment9(node.props["align"]?.string)) { children }
        case "ScrollView":
            PluginScroll(node: node, tree: tree)
        case "Text":
            Text(verbatim: label)
                .font(node.props["monospacedDigit"]?.bool == true ? font.monospacedDigit() : font)
                .fontWeight(weight)
                .multilineTextAlignment(textAlignment)
                .foregroundStyle(PluginColors.color(node.props["color"]?.string) ?? .primary)
                .lineLimit(node.props["lineLimit"]?.int)
        case "Icon":
            let size = cg("size") ?? 17
            Image(uiImage: MDIIcons.image(node.props["name"]?.string, size: size))
                .frame(width: size, height: size)
                .foregroundStyle(PluginColors.color(node.props["color"]?.string) ?? .primary)
                .accessibilityHidden(true)
        case "Button":
            PluginButton(node: node, label: label, dispatch: dispatch)
        case "Toggle":
            PluginToggle(node: node, dispatch: dispatch)
        case "Spacer":
            Spacer(minLength: cg("minLength"))
        case "Pressable":
            PluginPressable(node: node, dispatch: dispatch) { VStack(alignment: .leading, spacing: 0) { children } }
        case "Swipe":
            PluginSwipe(node: node, dispatch: dispatch) { VStack(alignment: .leading, spacing: 0) { children } }
        case "Pager":
            PluginPager(node: node, tree: tree, dispatch: dispatch)
        case "Slider":
            PluginSlider(node: node, dispatch: dispatch)
        case "Picker":
            PluginPicker(node: node, dispatch: dispatch)
        case "DatePicker":
            PluginDatePicker(node: node, dispatch: dispatch)
        case "TextField":
            PluginTextField(node: node, dispatch: dispatch)
        case "Progress":
            PluginProgress(node: node)
        case "Path":
            PluginPathView(node: node)
        case "Chart":
            PluginChart(node: node, dispatch: dispatch)
        case "Image":
            PluginImage(node: node)
        case "RadarMap":
            PluginRadarMap(node: node)
        case "ChildCard":
            PluginChildCard(node: node)
        default:
            EmptyView() // validated away; never reached
        }
    }

    @ViewBuilder private var children: some View {
        ForEach(node.children, id: \.self) { id in
            if let c = tree.node(id) { PluginNodeView(node: c, tree: tree) }
        }
    }

    /// Concatenated text children (`Text`, `Button`).
    private var label: String {
        node.children.compactMap { tree.node($0)?.text }.joined()
    }

    private func cg(_ k: String) -> CGFloat? { node.props[k]?.double.map { CGFloat($0) } }

    private var hAlign: HorizontalAlignment {
        switch node.props["align"]?.string {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }

    private var vAlign: VerticalAlignment {
        switch node.props["align"]?.string {
        case "top": return .top
        case "bottom": return .bottom
        default: return .center
        }
    }

    private var textAlignment: TextAlignment {
        switch node.props["alignment"]?.string {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }

    /// Where content sits when `fillWidth` / `fillHeight` / a fixed size gives it more room than it needs.
    private var frameAlignment: Alignment {
        switch node.type {
        case "Text":
            return Alignment(horizontal: textAlignment == .center ? .center : textAlignment == .trailing ? .trailing : .leading, vertical: .center)
        case "ZStack": return PluginStyle.alignment9(node.props["align"]?.string)
        case "VStack": return Alignment(horizontal: hAlign, vertical: .top)
        case "HStack", "ScrollView", "Pressable", "Swipe", "Pager", "ChildCard": return .topLeading
        default: return .center
        }
    }

    /// Where content sits in a fixed `width` / `height`, as in the web renderer: a stack's content centred along its
    /// axis and placed by `align` across it, a ZStack by `align`, a Text by `alignment`; anything else centred.
    private var fixedFrameAlignment: Alignment {
        switch node.type {
        case "Text", "ZStack": return frameAlignment
        case "VStack": return Alignment(horizontal: hAlign, vertical: .center)
        case "HStack": return Alignment(horizontal: .center, vertical: vAlign)
        default: return .center
        }
    }

    private var font: Font {
        if let size = node.props["size"]?.double {
            // A fixed size that still follows Dynamic Type, like the text styles.
            return .system(size: UIFontMetrics.default.scaledValue(for: size), design: .rounded)
        }
        switch node.props["style"]?.string {
        case "title": return .system(.title3, design: .rounded, weight: .semibold)
        case "headline": return Typo.cardTitle
        case "subheadline": return .system(.subheadline, design: .rounded)
        case "caption": return Typo.caption
        default: return .system(.body, design: .rounded)
        }
    }

    private var weight: Font.Weight? {
        switch node.props["weight"]?.string {
        case "regular": return .regular
        case "medium": return .medium
        case "semibold": return .semibold
        case "bold": return .bold
        default: return nil
        }
    }

    /// Fixed modifier order: padding → size → background → border → opacity → offset.
    @ViewBuilder private func styled(_ v: some View) -> some View {
        let p = node.props
        let bg = p["background"]?.string == "none" ? nil : PluginColors.color(p["background"]?.string)
        let border = PluginColors.color(p["borderColor"]?.string)
        let borderWidth = cg("borderWidth") ?? 0
        let radius = cg("cornerRadius") ?? 0
        let frameAlign = frameAlignment
        v.padding(cg("padding") ?? 0)
            .frame(width: cg("width"), height: cg("height"), alignment: fixedFrameAlignment)
            .frame(maxWidth: p["fillWidth"]?.bool == true ? .infinity : nil, maxHeight: p["fillHeight"]?.bool == true ? .infinity : nil,
                   alignment: frameAlign)
            .background {
                if let bg { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(bg.opacity(p["backgroundOpacity"]?.double ?? 0.15)) }
            }
            .overlay {
                if let border, borderWidth > 0 {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(border, lineWidth: borderWidth)
                }
            }
            .opacity(p["opacity"]?.double ?? 1)
            .offset(x: cg("offsetX") ?? 0, y: cg("offsetY") ?? 0)
    }
}

enum PluginStyle {
    static func alignment9(_ s: String?) -> Alignment {
        switch s {
        case "topLeading": return .topLeading
        case "top": return .top
        case "topTrailing": return .topTrailing
        case "leading": return .leading
        case "trailing": return .trailing
        case "bottomLeading": return .bottomLeading
        case "bottom": return .bottom
        case "bottomTrailing": return .bottomTrailing
        default: return .center
        }
    }
}

enum PluginColors {
    /// A colour token or `#rrggbb[aa]`; nil for anything else (and "none").
    static func color(_ token: String?) -> Color? {
        switch token {
        case "primary": return .primary
        case "secondary": return .secondary
        case "accent": return Theme.accent
        case "on": return .yellow
        case "off": return .secondary
        case "success": return .green
        case "warning": return .orange
        case "error": return .red
        case let s? where s.hasPrefix("#"): return hex(s)
        default: return nil
        }
    }

    static func color(_ j: JSON?) -> Color? { color(j?.string) }

    /// `#rrggbb` / `#rrggbbaa`.
    static func hex(_ s: String) -> Color? {
        let h = s.dropFirst()
        guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
        let rgba = h.count == 6 ? (v << 8 | 0xFF) : v
        return Color(.sRGB, red: Double((rgba >> 24) & 0xFF) / 255, green: Double((rgba >> 16) & 0xFF) / 255,
                     blue: Double((rgba >> 8) & 0xFF) / 255, opacity: Double(rgba & 0xFF) / 255)
    }

    /// Default series / segment colours, in order.
    static let palette: [Color] = [Theme.accent, .orange, .green, .purple, .pink, .teal, .yellow, .red]
}

/// Material Design Icons 7.4.47 (Pictogrammers; font under Apache 2.0, `Resources/mdi-LICENSE.txt`): the set the SDK's
/// storybook draws, so a plugin's `mdi:*` icons look the same in the app as on the web. `Resources/mdi-codepoints.json`
/// is name → codepoint from `@mdi/font`'s CSS (same version as the storybook's `@mdi/js`).
enum MDIIcons {
    static let fontName = "MaterialDesignIcons"

    private static let codepoints: [String: UInt32] = {
        if let url = Bundle.main.url(forResource: "materialdesignicons-webfont", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        guard let url = Bundle.main.url(forResource: "mdi-codepoints", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: UInt32].self, from: data)) ?? [:]
    }()

    /// `mdi:name` → its glyph. Other sets (`phu:`, `hue:`, `fapro:`…) by their MDI namesake; unknown names get
    /// `help-circle-outline`, like the web.
    static func glyph(_ name: String?) -> String {
        let key = name.map { n in n.firstIndex(of: ":").map { String(n[n.index(after: $0)...]) } ?? n } ?? ""
        let cp = codepoints[key] ?? codepoints["help-circle-outline"] ?? 0xF02D7
        return UnicodeScalar(cp).map { String(Character($0)) } ?? ""
    }

    private static let cache = NSCache<NSString, UIImage>()

    /// The glyph as a size × size template image (the web's 24-unit viewBox at `size` points), tinted by the
    /// foreground style. An image, not a Text: SwiftUI text falls back to another font for these private-use characters.
    static func image(_ name: String?, size: CGFloat = 17) -> UIImage {
        let key = "\(name ?? "")@\(size)" as NSString
        if let img = cache.object(forKey: key) { return img }
        _ = codepoints
        let font = UIFont(name: fontName, size: size) ?? .systemFont(ofSize: size)
        let text = NSAttributedString(string: glyph(name), attributes: [.font: font, .foregroundColor: UIColor.black])
        let img = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in text.draw(at: .zero) }
            .withRenderingMode(.alwaysTemplate)
        cache.setObject(img, forKey: key)
        return img
    }
}

private struct PluginButton: View {
    let node: PluginNode
    let label: String
    let dispatch: PluginDispatch?

    var body: some View {
        let b = Button {
            guard let cb = node.props["onPress"]?["$cb"]?.int else { return }
            dispatch?.send(cb, [:])
        } label: {
            Text(verbatim: label).font(.system(.subheadline, design: .rounded, weight: .medium))
        }
        .disabled(node.props["disabled"]?.bool == true || dispatch == nil)
        .accessibilityLabel(node.props["accessibilityLabel"]?.string ?? label)
        switch node.props["variant"]?.string {
        case "bordered": b.buttonStyle(.bordered).controlSize(.small)
        case "prominent": b.buttonStyle(.borderedProminent).controlSize(.small)
        default: b.buttonStyle(.borderless)
        }
    }
}

/// Native-owned: the switch flips at once, the plugin hears `onChange` and sends the real value back later.
private struct PluginToggle: View {
    let node: PluginNode
    let dispatch: PluginDispatch?
    @State private var local: Bool?

    var body: some View {
        let value = node.props["value"]?.bool ?? false
        Toggle(isOn: Binding(get: { local ?? value }, set: { v in
            local = v
            if let cb = node.props["onChange"]?["$cb"]?.int { dispatch?.send(cb, ["value": .bool(v)]) }
        })) { EmptyView() }
            .labelsHidden()
            .tint(Theme.accent)
            .disabled(node.props["disabled"]?.bool == true || dispatch == nil)
            .accessibilityLabel(node.props["accessibilityLabel"]?.string ?? "")
            .onChange(of: value) { local = nil }
            .task(id: local) {
                // No confirming value within 5 s (call failed or ignored): fall back to the plugin's value.
                guard local != nil else { return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !Task.isCancelled { local = nil }
            }
    }
}

private struct PluginScroll: View {
    let node: PluginNode
    let tree: PluginTree

    var body: some View {
        let horizontal = node.props["axis"]?.string == "horizontal"
        let spacing = node.props["spacing"]?.double.map { CGFloat($0) }
        ScrollView(horizontal ? .horizontal : .vertical, showsIndicators: node.props["showsIndicators"]?.bool ?? false) {
            if horizontal {
                LazyHStack(alignment: .top, spacing: spacing) { items }
            } else {
                LazyVStack(alignment: .leading, spacing: spacing) { items }
            }
        }
        .frame(maxHeight: node.props["maxHeight"]?.double.map { CGFloat($0) })
    }

    @ViewBuilder private var items: some View {
        ForEach(node.children, id: \.self) { id in
            if let c = tree.node(id) { PluginNodeView(node: c, tree: tree) }
        }
    }
}

/// `ChildCard`: a card config from the plugin's own config, drawn by the app like any dashboard card; with `as: "row"`
/// an entities-card row (entity id, `{entity, …}` or `{type, …}` incl. `custom:` rows), drawn like in an entities card.
private struct PluginChildCard: View {
    let node: PluginNode
    @Environment(\.pluginContext) private var ctx

    var body: some View {
        if let path = node.props["configPath"]?.string {
            if node.props["as"]?.string == "row" {
                if let r = PluginConfigPath.row(ctx.config, path: path) { EntitiesCardRow(row: r) }
            } else if let c = PluginConfigPath.card(ctx.config, path: path) {
                CardView(config: PluginConfigPath.applyOverrides(c, node.props["overrides"], readable: { ctx.caps?.canRead($0) ?? false }))
            }
        }
    }
}

/// `ChildCard.configPath` / `useTemplate` / `useUserMatch` paths (`cards[2]`, `card`, `sections[0].cards[1]`,
/// `states["Not home"]`, `["title-card"]`) into the card's config; same grammar as `CONFIG_PATH_PATTERN` and
/// `resolveConfigPath` in the SDK. Only an object with a string `type` is a card.
enum PluginConfigPath {
    static let pattern = PrimitiveSchema.Pattern(#"^([A-Za-z_][A-Za-z0-9_]{0,63}|\["[^"\\]{1,64}"\])(\.[A-Za-z_][A-Za-z0-9_]{0,63}|\[[0-9]{1,3}\]|\["[^"\\]{1,64}"\])*$"#)
    static let maxLength = 256
    static let forbidden: Set<String> = ["__proto__", "constructor", "prototype"]

    static func resolve(_ config: JSON, path: String) -> JSON? {
        guard path.utf16.count <= maxLength, pattern.matches(path) else { return nil }
        var cur = config
        var i = path.startIndex
        while i < path.endIndex {
            let c = path[i]
            if c == "." { i = path.index(after: i); continue }
            let key: String
            if c == "[" {
                let next = path.index(after: i)
                if path[next] == "\"" {
                    // `["…"]`: the pattern guarantees a closing `"]` and no quote or backslash inside.
                    guard let q = path[path.index(after: next)...].firstIndex(of: "\"") else { return nil }
                    key = String(path[path.index(after: next)..<q])
                    i = path.index(q, offsetBy: 2)
                } else {
                    guard let close = path[i...].firstIndex(of: "]"), let n = Int(path[next..<close]),
                          case .array(let a) = cur, a.indices.contains(n) else { return nil }
                    cur = a[n]
                    i = path.index(after: close)
                    continue
                }
            } else {
                let end = path[i...].firstIndex { $0 == "." || $0 == "[" } ?? path.endIndex
                key = String(path[i..<end])
                i = end
            }
            guard !forbidden.contains(key), case .object(let o) = cur, let v = o[key] else { return nil }
            cur = v
        }
        return cur
    }

    // MARK: Overrides (SDK 0.2.3)

    /// Keys an override may not pass through or carry: anything that triggers an action (same as
    /// `OVERRIDE_ACTION_KEYS` in `@homatic/testing`).
    static let overrideActionKeys = PrimitiveSchema.Pattern(#"(^|_)action$|^actions$|^perform_action$|^service(_data)?$|^data$|^target$|^confirmation$|^navigation_path$|^url(_path)?$"#)
    static let maxOverrides = 128

    enum Step: Equatable { case key(String), index(Int) }

    /// A config path as steps (`cards[2].title` → key cards, index 2, key title); nil when malformed.
    static func steps(_ path: String) -> [Step]? {
        guard path.utf16.count <= maxLength, pattern.matches(path) else { return nil }
        var out: [Step] = []
        var i = path.startIndex
        while i < path.endIndex {
            let c = path[i]
            if c == "." { i = path.index(after: i); continue }
            if c == "[" {
                let next = path.index(after: i)
                if path[next] == "\"" {
                    guard let q = path[path.index(after: next)...].firstIndex(of: "\"") else { return nil }
                    out.append(.key(String(path[path.index(after: next)..<q])))
                    i = path.index(q, offsetBy: 2)
                } else {
                    guard let close = path[i...].firstIndex(of: "]"), let n = Int(path[next..<close]) else { return nil }
                    out.append(.index(n))
                    i = path.index(after: close)
                }
            } else {
                let end = path[i...].firstIndex { $0 == "." || $0 == "[" } ?? path.endIndex
                out.append(.key(String(path[i..<end])))
                i = end
            }
        }
        return out.isEmpty ? nil : out
    }

    /// An override value: no action keys anywhere, every entity id readable.
    static func overrideValueOK(_ v: JSON, readable: (String) -> Bool, depth: Int = 0) -> Bool {
        guard depth <= 12 else { return false }
        switch v {
        case .string(let s): return !PluginCapabilities.isEntityID(s) || readable(s)
        case .array(let a): return a.allSatisfy { overrideValueOK($0, readable: readable, depth: depth + 1) }
        case .object(let o):
            return o.allSatisfy { !forbidden.contains($0.key) && !overrideActionKeys.matches($0.key) && overrideValueOK($0.value, readable: readable, depth: depth + 1) }
        default: return true
        }
    }

    /// Replaces `value` at `steps` in `j` when the current value is a string holding `${`; nil when the path is not allowed.
    private static func replacing(_ j: JSON, _ steps: ArraySlice<Step>, with value: JSON) -> JSON? {
        guard let first = steps.first else {
            if case .string(let s) = j, s.contains("${") { return value }
            return nil
        }
        switch (first, j) {
        case (.key(let k), .object(var o)):
            guard !forbidden.contains(k), !overrideActionKeys.matches(k), let cur = o[k],
                  let v = replacing(cur, steps.dropFirst(), with: value) else { return nil }
            o[k] = v
            return .object(o)
        case (.index(let n), .array(var a)):
            guard a.indices.contains(n), let v = replacing(a[n], steps.dropFirst(), with: value) else { return nil }
            a[n] = v
            return .array(a)
        default: return nil
        }
    }

    /// `ChildCard.overrides` (`[{path, json}]`) applied to the child card's config like the SDK mock: an override
    /// must lead to a templated (`${…}`) string, stay out of action keys, and its value may not hold action keys or
    /// name an entity the card can't read. Others are dropped; the rest apply in order.
    static func applyOverrides(_ card: JSON, _ overrides: JSON?, readable: (String) -> Bool) -> JSON {
        guard let list = overrides?.array, !list.isEmpty else { return card }
        var out = card
        for o in list.prefix(maxOverrides) {
            guard let path = o["path"]?.string, let s = steps(path), let text = o["json"]?.string,
                  let value = try? JSON.from(data: Data(text.utf8)), overrideValueOK(value, readable: readable),
                  let next = replacing(out, s[...], with: value) else { continue }
            out = next
        }
        return out
    }

    static func card(_ config: JSON, path: String) -> JSON? {
        guard let c = resolve(config, path: path), case .object(let o) = c, case .string = o["type"] else { return nil }
        return c
    }

    /// An entities-card row: an entity id string, or an object with a string `entity` or `type`
    /// (`childRowConfig` in @homatic/testing).
    static func row(_ config: JSON, path: String) -> JSON? {
        switch resolve(config, path: path) {
        case .string(let s)? where s.range(of: "^[a-z_][a-z0-9_]*\\.[a-z0-9_]+$", options: .regularExpression) != nil:
            return .string(s)
        case .object(let o)? where o["entity"]?.isString == true || o["type"]?.isString == true:
            return .object(o)
        default:
            return nil
        }
    }
}
