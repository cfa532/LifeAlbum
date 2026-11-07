import AVFoundation
import ImageIO
import Photos
import UIKit

/// Small derivatives use the shared disk policy; browsing never downloads originals.
actor ThumbnailStore {
    static let shared = ThumbnailStore()
    private static let pixelSize: CGFloat = 160
    private let cache = NSCache<NSString, UIImage>()
    private let diskRoot: URL
    private var generation = 0
    private var loading: Set<String> = []
    private var retries: [String: Date] = [:]
    private var transfersActive = false
    private var originalCovers: Set<String> = []
    private struct LocalJob: Sendable {
        let generation: Int
        let key: String
        let directory: URL
        let source: URL
        let kind: String
    }
    private var localQueue: [LocalJob] = []
    private var localKeys: Set<String> = []
    private var localWorkerRunning = false

    /// Pin the existing snapshot with a hard link, not a second full copy.
    /// The uploader can delete its snapshot and immediately send the next file.
    func enqueueLocalPreview(for object: DriveObject, source: URL) {
        guard ["image", "video"].contains(object.previewKind), readyCover(for: object) == nil else { return }
        let key = cacheKey(for: object)
        guard !localKeys.contains(key), localKeys.count < 8 else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifedrive-preview-\(UUID())", isDirectory: true)
        let pinned = directory.appendingPathComponent(source.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: source, to: pinned)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return
        }
        localKeys.insert(key)
        localQueue.append(LocalJob(generation: generation, key: key, directory: directory, source: pinned, kind: object.previewKind))
        startLocalWorker()
    }

    private func startLocalWorker() {
        guard !localWorkerRunning, !localQueue.isEmpty else { return }
        localWorkerRunning = true
        let job = localQueue.removeFirst()
        Task.detached(priority: .utility) { [self] in
            let image = await Self.preview(at: job.source, kind: job.kind)
            try? FileManager.default.removeItem(at: job.directory)
            await finishLocal(job, image: image)
        }
    }

    private func finishLocal(_ job: LocalJob, image: UIImage?) {
        if let image, job.generation == generation { save(image, key: job.key) }
        localKeys.remove(job.key)
        localWorkerRunning = false
        startLocalWorker()
    }

    private func save(_ image: UIImage, key: String, original: Bool = false) {
        if !original && originalCovers.contains(key) { return }
        if original { originalCovers.insert(key) }
        retries[key] = nil
        cache.setObject(image, forKey: key as NSString)
        if let data = image.jpegData(compressionQuality: 0.8) {
            try? data.write(to: diskRoot.appendingPathComponent(key), options: .atomic)
            Task { await MediaCachePolicy.shared.wrote(Int64(data.count)) }
        }
    }

    func setTransfersActive(_ active: Bool) { transfersActive = active }
    func clear() throws {
        generation += 1
        cache.removeAllObjects()
        retries.removeAll()
        originalCovers.removeAll()
        if FileManager.default.fileExists(atPath: diskRoot.path) {
            try FileManager.default.removeItem(at: diskRoot)
        }
        try FileManager.default.createDirectory(at: diskRoot, withIntermediateDirectories: true)
    }
    init(directory: URL? = nil) {
        diskRoot = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("lifedrive-covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskRoot, withIntermediateDirectories: true)
        cache.countLimit = 256
        // A force-quit skips defer. Only this store owns these directories,
        // and no preview task exists yet when the singleton is initialized.
        guard directory == nil else { return }
        let root = FileManager.default.temporaryDirectory
        for url in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where url.lastPathComponent.hasPrefix("lifedrive-preview-") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func cacheKey(for object: DriveObject) -> String {
        // Backup filenames include a source/content digest. Keep their covers
        // through the transition from a node receipt to an IPFS content ID.
        let identity = object.isBackup ? "backups:" + object.readPath : object.storageKey
        // v2 could persist ImageIO's incomplete-prefix output as a thumbnail.
        return HouseholdStore.cacheKey("media-preview-v3:" + identity)
    }

    func readyCover(for object: DriveObject) -> UIImage? {
        let key = cacheKey(for: object)
        let file = diskRoot.appendingPathComponent(key)
        if CacheRetention.expired(file) {
            cache.removeObject(forKey: key as NSString)
            try? FileManager.default.removeItem(at: file)
        }
        if let cached = cache.object(forKey: key as NSString) { CacheRetention.touch(file); return cached }
        guard let data = try? Data(contentsOf: diskRoot.appendingPathComponent(key)),
              let stored = Self.imagePreview(in: data) else { return nil }
        cache.setObject(stored, forKey: key as NSString)
        CacheRetention.touch(file)
        return stored
    }

    /// Reuse the fullscreen image without another file read or download.
    /// Finish the small derivative even if its page is dismissed in the meantime.
    func savePhotoPreview(for object: DriveObject, from image: UIImage) async {
        guard object.previewKind == "image" else { return }
        let key = cacheKey(for: object)
        let expectedGeneration = generation
        let expectedScope = HouseholdStore.cacheKey("media")
        let size = CGSize(width: 480, height: 480)
        let prepared = await image.byPreparingThumbnail(ofSize: size)
        let thumbnail = prepared ?? Self.rasterThumbnail(image, size: size)
        guard expectedGeneration == generation,
              expectedScope == HouseholdStore.cacheKey("media") else { return }
        save(thumbnail, key: key, original: true)
    }

    /// Prefer a completed local original without starting a network request.
    func cachedPreview(for object: DriveObject) async -> UIImage? {
        if object.previewKind == "image", let local = await FileCache.shared.completedCopy(of: object) {
            return await thumbnail(for: object, at: local)
        }
        return readyCover(for: object)
    }

    private nonisolated static func rasterThumbnail(_ image: UIImage, size: CGSize) -> UIImage {
        let scale = min(size.width / max(1, image.size.width), size.height / max(1, image.size.height))
        let target = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    }

    func photoLibraryThumbnail(for object: DriveObject, assetID: String) async -> UIImage? {
        let expectedGeneration = generation
        if let cached = readyCover(for: object) { return cached }
        let key = cacheKey(for: object)
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let asset = fetch.firstObject else { return nil }
        let request = LocalPhotoCover()
        let image = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in request.start(asset, continuation: continuation) }
        } onCancel: { request.cancel() }
        if let image, !Task.isCancelled, expectedGeneration == generation { save(image, key: key); return image }
        return nil
    }

    /// Browsing reads only an existing local copy or a node-generated derivative.
    /// An unsupported or failed preview keeps the file icon; it never downloads an original.
    func thumbnail(for object: DriveObject, at url: URL?, client: DriveClient? = nil, prefetch: Bool = false) async -> UIImage? {
        let expectedGeneration = generation
        guard ["image", "video"].contains(object.previewKind), !Task.isCancelled else { return nil }
        let key = cacheKey(for: object)
        let original = object.previewKind == "image" && url?.isFileURL == true
        if let cached = readyCover(for: object), !original || originalCovers.contains(key) { return cached }
        if localKeys.contains(key) { return nil }
        guard !loading.contains(key), url?.isFileURL == true || (retries[key] ?? .distantPast) <= Date() else { return nil }
        if prefetch && transfersActive { return nil }
        loading.insert(key)
        defer { loading.remove(key) }
        let image: UIImage?
        if let url, url.isFileURL {
            image = await Self.preview(at: url, kind: object.previewKind)
        } else {
            guard let client else { return nil }
            do {
                switch try await client.nodeThumbnail(for: object) {
                case .ready(let data): image = Self.imagePreview(in: data)
                case .pending(let delay):
                    if expectedGeneration == generation { retries[key] = Date().addingTimeInterval(delay) }
                    return nil
                case .unavailable:
                    if expectedGeneration == generation { retries[key] = Date().addingTimeInterval(300) }
                    return nil
                }
            } catch {
                if !Task.isCancelled, expectedGeneration == generation { retries[key] = Date().addingTimeInterval(60) }
                return nil
            }
        }
        guard expectedGeneration == generation, !Task.isCancelled else { return nil }
        guard let image else { retries[key] = Date().addingTimeInterval(60); return nil }
        save(image, key: key, original: original)
        return readyCover(for: object) ?? image
    }

    /// A prefix may contain a complete EXIF preview, but decoding the prefix
    /// itself can return a grey, unfinished image. Never cache that as a cover.
    nonisolated static func embeddedImage(in prefix: Data) -> UIImage? {
        guard let embedded = EmbeddedImagePreview.jpeg(in: prefix),
              let source = CGImageSourceCreateWithData(embedded as CFData, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.pixelSize,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        // EXIF thumbnail pixels use the parent image orientation.
        let parentSource = CGImageSourceCreateWithData(prefix as CFData, nil)
        let properties = parentSource.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let orientations: [UIImage.Orientation] = [.up, .upMirrored, .down, .downMirrored, .leftMirrored, .right, .rightMirrored, .left]
        return UIImage(cgImage: image, scale: 1, orientation: orientations[max(1, min(8, orientation)) - 1])
    }

    nonisolated static func imagePreview(in data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.pixelSize,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: pixels)
    }

    nonisolated static func preview(at url: URL, kind: String) async -> UIImage? {
        // Inspect image bytes as well as the declared media type/extension.
        if let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.pixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return UIImage(cgImage: image)
            }
        }
        guard kind == "video" else { return nil }
        return await videoFrame(asset: AVURLAsset(url: url))
    }

    private nonisolated static func videoFrame(asset: AVAsset) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: pixelSize, height: pixelSize)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 3, preferredTimescale: 600)
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            generator.cancelAllCGImageGeneration()
        }
        defer { deadline.cancel() }
        return await withTaskCancellationHandler {
            guard let (image, _) = try? await generator.image(at: CMTime(seconds: 0, preferredTimescale: 600)),
                  !Task.isCancelled else { return nil }
            return UIImage(cgImage: image)
        } onCancel: { generator.cancelAllCGImageGeneration() }
    }
}

/// Photos can supply an existing device thumbnail without exporting the
/// original or downloading it from iCloud. Complete/cancel exactly once.
private final class LocalPhotoCover: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var requestID: PHImageRequestID?
    private var finished = false

    func start(_ asset: PHAsset, continuation: CheckedContinuation<UIImage?, Never>) {
        lock.lock()
        if finished { lock.unlock(); continuation.resume(returning: nil); return }
        self.continuation = continuation
        lock.unlock()
        let options = PHImageRequestOptions()
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        let id = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 160, height: 160), contentMode: .aspectFit, options: options) { [self] image, _ in
            complete(image)
        }
        lock.lock()
        requestID = id
        let stop = finished
        lock.unlock()
        if stop { PHImageManager.default().cancelImageRequest(id) }
    }

    private func complete(_ image: UIImage?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: image)
    }

    func cancel() {
        complete(nil)
        lock.lock(); let id = requestID; lock.unlock()
        if let id { PHImageManager.default().cancelImageRequest(id) }
    }
}
