import AVFoundation
import ImageIO
import UIKit

/// Covers for the file rows, cached by content id.
///
/// The two kinds differ on purpose. An image is fetched and decoded down by
/// ImageIO; a video is only covered when its bytes are already on this phone.
///
/// The tempting version of the second one -- point AVFoundation at the remote
/// file and let it range-request its way to a frame -- was tried and measured.
/// It reads until it finds the movie index, which in most files sits at the
/// end, so it pulls the entire video. The web client hit the same wall drawing
/// covers from downloaded blobs. Nothing here fetches a video.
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
            // A video that is not on disk yet has no cover, and that is not a
            // failure -- it becomes one the moment the file is cached, so this
            // returns without marking the key failed and stays retryable.
            guard let local = await FileCache.shared.completedCopy(of: object) else { return nil }
            image = await videoFrame(at: local)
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

    /// From a file already on disk, never from the node.
    ///
    /// Generating a cover from a streaming asset looked cheap and was not.
    /// AVFoundation reads until it finds the movie index, and in a file whose
    /// `moov` sits at the end -- which is most of them -- that means the whole
    /// file: 74 MB measured to draw four 160px thumbnails, and a 2 GB film
    /// would have pulled 2 GB. Worse, every 512KB range is its own
    /// household_request and so its own interpreter entry, so one screen of
    /// videos saturated ixgo and unrelated screens timed out behind it.
    ///
    /// A local file has none of that: the index is one seek away and nothing
    /// touches the network. The cost is that a video only gets a cover once it
    /// has been played, which is the point at which its bytes are on disk
    /// anyway. Covering one that has never been opened needs a poster made on
    /// the node at upload time, not the phone dragging the file across to look
    /// at one frame.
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
