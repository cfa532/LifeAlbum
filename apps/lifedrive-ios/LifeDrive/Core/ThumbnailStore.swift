import AVFoundation
import ImageIO
import UIKit

/// Covers for the file rows, cached by content id.
///
/// The two kinds differ on purpose. An image is fetched and decoded down by
/// ImageIO; a video is never fetched -- AVFoundation range-requests only what it
/// needs for one frame, so a two-gigabyte film costs a few hundred kilobytes.
/// The web client learned this the hard way: drawing covers from downloaded
/// blobs once pulled entire videos across the network to show one frame.
actor ThumbnailStore {
    static let shared = ThumbnailStore()

    /// Enough for a row on a 3x screen.
    private static let pixelSize: CGFloat = 160
    /// A cover is not a reason to move 50 MB. Larger images keep their icon.
    private static let maximumSourceBytes: Int64 = 20 * 1024 * 1024

    private let cache = NSCache<NSString, UIImage>()
    /// Memory alone meant every relaunch re-fetched every photo.
    private let diskRoot: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = base.appendingPathComponent("lifedrive-covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()
    /// So a broken file is not retried every time its row scrolls back.
    private var failed: Set<String> = []

    /// The cover already decoded, or nothing. Never fetches.
    ///
    /// The full-screen viewer opens on whatever this returns, so it must answer
    /// in the same frame as the tap: the point is that no black rectangle is
    /// ever shown while something is being read.
    func readyCover(for object: DriveObject) -> UIImage? {
        let key = HouseholdStore.cacheKey(object.contentID.isEmpty ? object.path : object.contentID)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        guard let data = try? Data(contentsOf: diskRoot.appendingPathComponent(key)),
              let stored = UIImage(data: data) else { return nil }
        cache.setObject(stored, forKey: key as NSString)
        return stored
    }

    func thumbnail(for object: DriveObject, at url: URL) async -> UIImage? {
        let key = HouseholdStore.cacheKey(object.contentID.isEmpty ? object.path : object.contentID)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        if failed.contains(key) { return nil }
        if let data = try? Data(contentsOf: diskRoot.appendingPathComponent(key)),
           let stored = UIImage(data: data) {
            cache.setObject(stored, forKey: key as NSString)
            return stored
        }

        let image: UIImage?
        switch object.kind {
        case "image":
            image = object.size <= Self.maximumSourceBytes ? await decodedImage(at: url) : nil
        case "video":
            image = await videoFrame(for: object, at: url)
        default:
            image = nil
        }
        guard let image else {
            failed.insert(key)
            return nil
        }
        cache.setObject(image, forKey: key as NSString)
        if let data = image.jpegData(compressionQuality: 0.8) {
            try? data.write(to: diskRoot.appendingPathComponent(key), options: .atomic)
        }
        return image
    }

    private func decodedImage(at url: URL) async -> UIImage? {
        guard let (data, _) = try? await HouseholdStore.transport(for: url).data(from: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // Decoded straight to thumbnail size: the full-resolution bitmap of a
        // large photo is never built.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.pixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// The asset comes from `VideoStream` rather than straight from the URL.
    ///
    /// A household file is addressed with a scheme of ours, served by a
    /// URLProtocol on our own URLSession -- which AVFoundation does not use. A
    /// bare `AVURLAsset` on that URL therefore never loaded a byte, and no
    /// household video has ever had a cover. `VideoStream` is what builds an
    /// asset AVFoundation can read, so the cover is taken from the same asset a
    /// play uses, and the bytes fetched for the frame are the ones a later play
    /// would have fetched anyway.
    private func videoFrame(for object: DriveObject, at url: URL) async -> UIImage? {
        let stream = await VideoStream(object: object, remote: url)
        let generator = AVAssetImageGenerator(asset: await stream.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: Self.pixelSize, height: Self.pixelSize)
        // A frame at exactly zero is black in plenty of videos, so ask a little
        // way in and let the generator settle for what is nearby.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 3, preferredTimescale: 600)
        let frame = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600))
        // The asset's resource loader is held weakly, and the stream is what
        // owns it. Released early, the generator stalls on a loader that is
        // already gone.
        return withExtendedLifetime(stream) { frame.map { UIImage(cgImage: $0.image) } }
    }
}
