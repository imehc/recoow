import ImageIO
import UIKit

/// 同一份数据最多解码一次 JPEG/PNG/HEIC 并缓存结果，且做降采样，
/// 使列表小缩略图无需解码全分辨率位图。
/// 对于 `ImageReference`，优先按 `assetID` 直接查询内存缓存，未命中时再在后台线程
/// 查询对象存储并解码，避免列表滚动与页面转场在主线程同步查库和读盘。
nonisolated enum ThumbnailImageLoader {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    static func invalidateAll() {
        cache.removeAllObjects()
    }

    static func cachedImage(for reference: ImageReference, preferredPixelSize: Int) -> UIImage? {
        guard let key = cacheKey(for: reference, preferredPixelSize: preferredPixelSize) else {
            return nil
        }
        return cache.object(forKey: key)
    }

    static func loadImage(for reference: ImageReference, preferredPixelSize: Int) async -> UIImage? {
        let pixelSize = max(1, preferredPixelSize)
        if let key = cacheKey(for: reference, preferredPixelSize: pixelSize),
           let cached = cache.object(forKey: key) {
            return cached
        }

        return await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return nil }
            guard let data = reference.resolvedData, data.isEmpty == false else { return nil }
            guard !Task.isCancelled else { return nil }

            let dataKey = dataCacheKey(data: data, pixelSize: pixelSize)
            let decoded: UIImage?
            if let existing = cache.object(forKey: dataKey) {
                decoded = existing
            } else if let fresh = decode(data: data, maxPixelSize: pixelSize) {
                store(fresh, forKey: dataKey)
                decoded = fresh
            } else {
                decoded = nil
            }

            if let decoded, let refKey = cacheKey(for: reference, preferredPixelSize: pixelSize) {
                store(decoded, forKey: refKey)
            }
            return decoded
        }.value
    }

    static func image(data: Data?, preferredPixelSize: Int) -> UIImage? {
        guard let data, data.isEmpty == false else { return nil }
        let pixelSize = max(1, preferredPixelSize)
        let key = dataCacheKey(data: data, pixelSize: pixelSize)

        if let cached = cache.object(forKey: key) {
            return cached
        }

        guard let decoded = decode(data: data, maxPixelSize: pixelSize) else {
            return nil
        }

        store(decoded, forKey: key)
        return decoded
    }

    private static func cacheKey(for reference: ImageReference, preferredPixelSize: Int) -> NSString? {
        let pixelSize = max(1, preferredPixelSize)
        if let assetID = reference.assetID {
            let dbTag = MediaAssetObjectStore.shared.databaseIdentity.map { String(UInt(bitPattern: $0)) } ?? "none"
            return "asset|\(dbTag)|\(pixelSize)|\(assetID)" as NSString
        }
        if let data = reference.data, data.isEmpty == false {
            return dataCacheKey(data: data, pixelSize: pixelSize)
        }
        return nil
    }

    private static func dataCacheKey(data: Data, pixelSize: Int) -> NSString {
        "\(pixelSize)|\(data.count)|\(data.hashValue)" as NSString
    }

    private static func store(_ image: UIImage, forKey key: NSString) {
        if let cgImage = image.cgImage {
            cache.setObject(image, forKey: key, cost: cgImage.width * cgImage.height * 4)
        } else {
            cache.setObject(image, forKey: key)
        }
    }

    private static func decode(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary

        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) {
            return UIImage(cgImage: image)
        }

        return UIImage(data: data)
    }
}
