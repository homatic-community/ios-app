import SwiftUI

/// The feedback offer: a glass capsule at the top (not a sheet), gone after 10 s, on ✕ or a swipe up. A tap opens the survey.
struct FeedbackBanner: View {
    let onOpen: () -> Void
    /// `true`: ✕ or swipe (not again for this version); `false`: timed out.
    let onDismiss: (_ byUser: Bool) -> Void
    /// Off in the catalog: the snapshot must not race the timer.
    var autoHide = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("How do you like Homatic?")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("1 minute of feedback")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { onDismiss(true) } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Not now"))
        }
        .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 10)
        .frame(maxWidth: 500)
        .glassBackground(Capsule())
        .contentShape(Capsule())
        .onTapGesture(perform: onOpen)
        .gesture(DragGesture(minimumDistance: 8).onEnded { v in
            if v.translation.height < -12 { onDismiss(true) }
        })
        .task {
            guard autoHide else { return }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled { onDismiss(false) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
    }
}
