import SwiftUI

/// `AsyncImage` that loads the HA server's own pictures with the client certificate (mTLS), which `AsyncImage`'s
/// `URLSession.shared` can't present. Without a certificate, or for another host, it is plain `AsyncImage`.
/// Keeps the last picture while the next one loads (a camera still's refresh doesn't blink).
struct HAAsyncImage<Content: View>: View {
    let url: URL?
    var transaction = Transaction()
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @Environment(HAStore.self) private var store: HAStore?
    @State private var phase: AsyncImagePhase = .empty

    init(url: URL?, transaction: Transaction = Transaction(), @ViewBuilder content: @escaping (AsyncImagePhase) -> Content) {
        self.url = url
        self.transaction = transaction
        self.content = content
    }

    var body: some View {
        if let url, ClientCertificate.isSet, let store, store.connection.session(for: url) === URLSession.haShared {
            ZStack {
                // The load hangs on a view that is always there: `content` may draw nothing until the picture is in.
                Color.clear.frame(width: 0, height: 0).task(id: url) { await load(url) }
                content(phase)
            }
        } else {
            AsyncImage(url: url, transaction: transaction, content: content)
        }
    }

    private func load(_ url: URL) async {
        do {
            let (data, resp) = try await URLSession.haShared.data(from: url)
            guard !Task.isCancelled else { return }
            guard (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
                  let img = UIImage(data: data) else { phase = .failure(URLError(.cannotDecodeContentData)); return }
            withTransaction(transaction) { phase = .success(Image(uiImage: img)) }
        } catch {
            if !Task.isCancelled { phase = .failure(error) }
        }
    }
}

extension HAAsyncImage {
    /// `AsyncImage(url:content:placeholder:)`.
    init<I: View, P: View>(url: URL?, @ViewBuilder content: @escaping (Image) -> I,
                           @ViewBuilder placeholder: @escaping () -> P) where Content == _ConditionalContent<I, P> {
        self.init(url: url) { phase in
            if let img = phase.image { content(img) } else { placeholder() }
        }
    }
}
