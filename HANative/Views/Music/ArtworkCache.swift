import ImageIO
import UIKit

/// Cover art decoded at the size it is drawn, kept in memory: a shelf scrolled back into view shows its covers at once
/// instead of downloading and decoding full-size pictures again on the main thread (`AsyncImage` keeps nothing).
enum ArtworkCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 64 << 20
        return c
    }()

    private static func key(_ url: URL, _ pixels: Int) -> NSString { "\(pixels)|\(url.absoluteString)" as NSString }

    static func cached(_ url: URL, pixels: Int) -> UIImage? { cache.object(forKey: key(url, pixels)) }

    static func load(_ url: URL, pixels: Int, session: URLSession) async -> UIImage? {
        if let img = cached(url, pixels: pixels) { return img }
        guard let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { return nil }
        let img = await Task.detached(priority: .userInitiated) { downsample(data, pixels: pixels) }.value
        if let img { cache.setObject(img, forKey: key(url, pixels), cost: img.cgImage.map { $0.bytesPerRow * $0.height } ?? 0) }
        return img
    }

    /// Decoded off the main thread, no bigger than `pixels` on the long side.
    private nonisolated static func downsample(_ data: Data, pixels: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}
