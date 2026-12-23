import SwiftUI
import UIKit

/// The signed-in user's picture, name and role (Profile tab icon and header). Kept in Caches, so the tab bar and
/// header show them at launch, before the socket connects.
@Observable @MainActor
final class UserAvatar {
    private(set) var name = ""
    private(set) var role = ""
    /// The full picture (header); nil: initials.
    private(set) var image: UIImage?
    /// Circular, tab bar sized; nil: the generic person symbol.
    private(set) var tabIcon: UIImage?
    @ObservationIgnored private var picture: URL?
    @ObservationIgnored private var useCache = true

    private static let tabIconSize: CGFloat = 26
    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("user-avatar.json")
    }

    private struct Cached: Codable {
        var name: String
        var role: String
        var picture: URL?
        var data: Data?
    }

    init() {
        guard let raw = try? Data(contentsOf: Self.file), let c = try? JSONDecoder().decode(Cached.self, from: raw) else { return }
        name = c.name
        role = c.role
        picture = c.picture
        setImage(c.data.flatMap(UIImage.init(data:)))
    }

    /// Offline (mock) store: starts empty and never touches the cache file.
    func detach() {
        useCache = false
        name = ""; role = ""; picture = nil
        setImage(nil)
    }

    /// Sign out: the next user mustn't see this one's picture.
    static func clear() { try? FileManager.default.removeItem(at: file) }

    func update(name: String, role: String, picture: URL?, session: URLSession = .shared) async {
        // By path: the same picture over the local or the remote route isn't a new one.
        let pictureChanged = picture?.path() != self.picture?.path() || (picture != nil && image == nil)
        guard name != self.name || role != self.role || pictureChanged else { return }
        self.name = name
        self.role = role
        var data: Data?
        if pictureChanged {
            self.picture = picture
            if let picture {
                data = try? await session.data(from: picture).0
                guard self.picture == picture else { return } // a newer update took over
                let img = data.flatMap(UIImage.init(data:))
                if img == nil { data = nil }
                setImage(img)
            } else {
                setImage(nil)
            }
        } else {
            data = image?.pngData()
        }
        save(data)
    }

    private func setImage(_ img: UIImage?) {
        image = img
        tabIcon = img.map { Self.circular($0, side: Self.tabIconSize) }
    }

    private func save(_ data: Data?) {
        guard useCache else { return }
        let c = Cached(name: name, role: role, picture: picture, data: data)
        guard let raw = try? JSONEncoder().encode(c) else { return }
        try? raw.write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Center-cropped square, clipped to a circle, `side` points across.
    static func circular(_ img: UIImage, side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).addClip()
            let scale = max(side / img.size.width, side / img.size.height)
            let w = img.size.width * scale, h = img.size.height * scale
            img.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }.withRenderingMode(.alwaysOriginal)
    }

    /// Up to two initials, like HA's frontend ("Kovács Anna" → "KA").
    static func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
    }
}

/// The user's picture in a circle, or their initials on an accent circle.
struct AvatarView: View {
    let size: CGFloat
    @Environment(HAStore.self) private var store

    var body: some View {
        Group {
            if let img = store.avatar.image {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Circle().fill(Color.accentColor.gradient)
                    .overlay {
                        let initials = UserAvatar.initials(store.avatar.name)
                        if initials.isEmpty {
                            Image(systemName: "person.fill").font(.system(size: size * 0.45))
                        } else {
                            Text(initials).font(.system(size: size * 0.38, weight: .semibold))
                        }
                    }
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
