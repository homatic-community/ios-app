import SwiftUI

struct EntityIcon: View {
    let symbol: String
    var color: Color = .secondary
    var size: CGFloat = 36
    var filled = false
    private let scale = UIScale()

    var body: some View {
        let size = size * scale.value
        let narrow = Icons.isNarrow(symbol)
        Image(systemName: UIImage(systemName: symbol) != nil ? symbol : "circle.grid.2x2")
            .font(.system(size: size * (narrow ? 0.55 : 0.45), weight: Icons.weight(symbol, default: .medium)))
            .symbolRenderingMode(narrow ? .monochrome : .hierarchical)
            .foregroundStyle(color)
            .pendingIndicator()
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(filled ? 0.2 : 0.12)))
    }
}
