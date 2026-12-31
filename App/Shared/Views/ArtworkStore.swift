import CoreGraphics
import Foundation
import ImageIO

/// Decoded pictures kept in memory, so a card that scrolls back is drawn in the first frame,
/// and decoded off the main thread.
final class ArtworkStore: @unchecked Sendable {
    static let shared = ArtworkStore()
    /// The longest side kept, in pixels: nothing the app asks the server for is larger.
    static let maxPixels = 2048

    private let cache = NSCache<NSURL, CGImage>()

    private let fetchData: @Sendable (URL) async -> Data?
    private let decodeData: @Sendable (Data) -> CGImage?

    init(limitBytes: Int = 96 << 20,
         fetch: @escaping @Sendable (URL) async -> Data? = ArtworkStore.fromCacheOrServer,
         decode: @escaping @Sendable (Data) -> CGImage? = ArtworkStore.decode) {
        cache.totalCostLimit = limitBytes
        fetchData = fetch
        decodeData = decode
    }

    /// A picture already in memory, without waiting. nil: `load` has to be awaited.
    func ready(_ url: URL) -> CGImage? {
        cache.object(forKey: url as NSURL)
    }

    /// From memory; else fetched and decoded, and kept. nil when it can't be fetched or isn't a picture.
    /// No request is shared between callers: `fetch` runs in the caller's own task, so a card that
    /// scrolls away cancels its request.
    func load(_ url: URL) async -> CGImage? {
        if let image = ready(url) { return image }
        guard let data = await fetchData(url) else { return nil }
        // Off the main thread even when `load` is called from the main actor.
        let decode = decodeData
        let image: CGImage? = await Task.detached(priority: .userInitiated) { decode(data) }.value
        guard let image else { return nil }
        cache.setObject(image, forKey: url as NSURL, cost: Self.cost(image))
        return image
    }

    // Not AsyncImage: iOS asks the server again even for a saved image, so offline the poster was
    // lost. An artwork URL carries the image's tag, so a saved copy is never stale.
    /// The request `Artwork` makes: the URL cache first, the server only when it has nothing.
    static func fromCacheOrServer(_ url: URL) async -> Data? {
        guard let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)) else { return nil }
        return data
    }

    /// Decoded now (not lazily at first draw), turned upright, and no larger than `maxPixels` on its
    /// longest side. ImageIO never scales a thumbnail up, so a small picture keeps its size.
    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxPixels] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    /// What a picture takes in memory, for the cache's limit.
    static func cost(_ image: CGImage) -> Int {
        image.bytesPerRow * image.height
    }
}