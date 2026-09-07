import AVFoundation
import ImageIO
import UIKit

/// Covers for the file rows.
///
/// The web client carries a hard-won comment about this: drawing thumbnails from
/// downloaded blobs once pulled entire videos across the network to show one
/// frame. The same trap is easier to fall into here, because URLSession has no
/// equivalent of an `<img>` that fetches only what it needs. So the two kinds
/// are handled differently on purpose:
///
/// - an **image** is fetched and decoded down by ImageIO, which is what the
///   browser does too, and is bounded by `maximumSourceBytes`;
/// - a **video** is never fetched. AVFoundation range-requests the parts of the
///   file it needs to produce one frame, which the node's /mm/ URL serves --
///   verified 206 -- so a two-gigabyte film costs a few hundred kilobytes.
///
/// Results are cached by content id. That id is the file's CID, so it is stable
/// across renames and moves and changes exactly when the bytes do.
actor ThumbnailStore {
    static let shared = ThumbnailStore()

    /// Enough for a row on a 3x screen, and small enough that a folder of them
    /// costs little memory.
    private static let pixelSize: CGFloat = 160
    /// A cover is a convenience, not a reason to move 50 MB over a household
    /// connection. Larger images keep their icon.
    private static let maximumSourceBytes: Int64 = 20 * 1024 * 1024

    private let cache = NSCache<NSString, UIImage>()
    /// Memory alone meant every relaunch re-fetched every photo in the folder.
    /// Covers are small and keyed by content id, so they belong on disk beside
    /// the files they came from.
    private let diskRoot: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = base.appendingPathComponent("lifedrive-covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()
    /// Files that produced nothing, so a broken or unreadable one is not
    /// retried every time its row scrolls back into view.
    private var failed: Set<String> = []

    func thumbnail(for object: DriveObject, at url: URL) async -> UIImage? {
        let key = object.contentID.isEmpty ? object.path : object.contentID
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
            image = await videoFrame(at: url)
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
        guard let (data, _) = try? await URLSession.shared.data(from: url),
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

    private func videoFrame(at url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: Self.pixelSize, height: Self.pixelSize)
        // A frame at exactly zero is black in plenty of videos, so ask a little
        // way in and let the generator settle for what is nearby.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 3, preferredTimescale: 600)
        guard let (cgImage, _) = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
