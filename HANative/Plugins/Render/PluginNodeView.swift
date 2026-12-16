import SwiftUI

/// Sends a callback (`{"$cb": n}`) back to the plugin. Nil: callbacks are off (cached first paint, error state).
struct PluginDispatch {
    let send: (Int, JSON) -> Void
}

private struct PluginDispatchKey: EnvironmentKey { static let defaultValue: PluginDispatch? = nil }
extension EnvironmentValues {
    var pluginDispatch: PluginDispatch? {
        get { self[PluginDispatchKey.self] }
        set { self[PluginDispatchKey.self] = newValue }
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

/// One primitive → SwiftUI. Plugins can't present anything outside their card: no links, sheets, alerts or overlays.
struct PluginNodeView: View {
    let node: PluginNode
    let tree: PluginTree
    @Environment(\.pluginDispatch) private var dispatch

    var body: some View {
        styled(content)
    }

    @ViewBuilder private var content: some View {
        switch node.type {
        case "VStack":
            VStack(alignment: hAlign, spacing: cg("spacing")) { children }
        case "HStack":
            HStack(alignment: vAlign, spacing: cg("spacing")) { children }
        case "Text":
            Text(verbatim: label)
                .font(font)
                .fontWeight(weight)
                .foregroundStyle(PluginColors.color(node.props["color"]?.string) ?? .primary)
                .lineLimit(node.props["lineLimit"]?.int)
        case "Icon":
            Image(systemName: Icons.symbol(mdi: node.props["name"]?.string, entity: nil))
                .font(.system(size: cg("size") ?? 17))
                .foregroundStyle(PluginColors.color(node.props["color"]?.string) ?? .primary)
                .accessibilityHidden(true)
        case "Button":
            PluginButton(node: node, label: label, dispatch: dispatch)
        case "Toggle":
            PluginToggle(node: node, dispatch: dispatch)
        case "Spacer":
            Spacer(minLength: cg("minLength"))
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

    private var font: Font {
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

    /// Fixed modifier order: padding → background → opacity.
    @ViewBuilder private func styled(_ v: some View) -> some View {
        let bg = PluginColors.color(node.props["background"]?.string)
        v.padding(cg("padding") ?? 0)
            .background {
                if let bg { RoundedRectangle(cornerRadius: cg("cornerRadius") ?? 0, style: .continuous).fill(bg.opacity(0.15)) }
            }
            .opacity(node.props["opacity"]?.double ?? 1)
    }
}

enum PluginColors {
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
        default: return nil
        }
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
