import UserNotifications

/// Runs before an HA notification with buttons or a picture is shown (`mutable-content`, set by the relay):
/// registers its button set as a category and attaches the picture (a camera's current frame, or `image`).
/// Has ~30 s; if time runs out the notification is shown as it came.
final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        original = request.content
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent,
              let push = PushContent(request.content.userInfo) else {
            contentHandler(request.content)
            return
        }
        work = Task { @MainActor in
            if let category = push.category {
                await PushContent.register(category)
                content.categoryIdentifier = category.identifier
            }
            if let image = push.image, let attachment = await Self.attachment(image) {
                content.attachments = [attachment]
            }
            self.finish(content)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        if let original { finish(original) }
    }

    private func finish(_ content: UNNotificationContent) {
        contentHandler?(content)
        contentHandler = nil
    }

    @MainActor
    private static func attachment(_ image: PushContent.Image) async -> UNNotificationAttachment? {
        let data: Data
        do {
            switch image {
            case .ha(let path): data = try await HAQuickClient.data(path)
            case .external(let url): data = try await external(url)
            }
        } catch {
            return nil
        }
        // The attachment is moved into the notification's store; its type comes from the file extension.
        let ext = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "image", url: file)
    }

    /// iOS's limit for image attachments; the extension's memory is small, so nothing bigger is read in.
    private static let maxImageBytes = 10 << 20

    /// A picture from anywhere but the HA server: to disk first (no cookies, no cache), size-checked before it is read.
    private static func external(_ url: URL) async throws -> Data {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (file, resp) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        guard (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              size <= maxImageBytes else { throw URLError(.dataLengthExceedsMaximum) }
        return try Data(contentsOf: file)
    }
}
