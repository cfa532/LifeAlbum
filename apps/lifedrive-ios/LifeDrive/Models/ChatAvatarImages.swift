import Foundation
import ImageIO
import UIKit

/// Share small decoded images across repeated messages without retaining full-size bitmaps.
enum ChatAvatarImages {
    static let cache: NSCache<NSData, UIImage> = {
        let cache = NSCache<NSData, UIImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
    private static let lock=NSLock()
    private static var epoch:UInt64=0
    static func clear(){lock.lock();defer{lock.unlock()};epoch &+= 1;cache.removeAllObjects()}
    static func cached(_ data: Data) -> UIImage? { cache.object(forKey: data as NSData) }
    static func image(_ data: Data) -> UIImage? {
        if let image = cache.object(forKey: data as NSData) { return image }
        lock.lock();let expected=epoch;lock.unlock()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 160,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: pixels)
        lock.lock()
        if expected==epoch {cache.setObject(image, forKey: data as NSData, cost: pixels.bytesPerRow * pixels.height)}
        lock.unlock()
        return image
    }
}
