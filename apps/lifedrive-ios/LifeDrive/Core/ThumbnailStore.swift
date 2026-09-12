import AVFoundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// Only small derivatives are retained. Originals fetched for covers live in
/// a temporary directory and are removed on success, failure or cancellation.
actor ThumbnailStore {
    static let shared = ThumbnailStore()
    private static let pixelSize: CGFloat = 160
    private let cache = NSCache<NSString, UIImage>()
    private let diskRoot: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = base.appendingPathComponent("lifedrive-covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()
    private var loading: Set<String> = []
    private var retries: [String: Date] = [:]
    private var activeDownloads = 0
    private var visibleRequests = 0
    private var transfersActive = false
    private struct LocalJob: Sendable {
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
        localQueue.append(LocalJob(key: key, directory: directory, source: pinned, kind: object.previewKind))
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
        if let image { save(image, key: job.key) }
        localKeys.remove(job.key)
        localWorkerRunning = false
        startLocalWorker()
    }

    private func save(_ image: UIImage, key: String) {
        retries[key] = nil
        cache.setObject(image, forKey: key as NSString)
        if let data = image.jpegData(compressionQuality: 0.8) {
            try? data.write(to: diskRoot.appendingPathComponent(key), options: .atomic)
        }
    }

    func setTransfersActive(_ active: Bool) { transfersActive = active }
    func remotePreviewsAllowed() -> Bool { !transfersActive }

    private init() {
        cache.countLimit = 256
        // A force-quit skips defer. Only this store owns these directories,
        // and no preview task exists yet when the singleton is initialized.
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
        return HouseholdStore.cacheKey("media-preview-v2:" + identity)
    }

    func readyCover(for object: DriveObject) -> UIImage? {
        let key = cacheKey(for: object)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        guard let data = try? Data(contentsOf: diskRoot.appendingPathComponent(key)),
              let stored = UIImage(data: data) else { return nil }
        cache.setObject(stored, forKey: key as NSString)
        return stored
    }

    func photoLibraryThumbnail(for object: DriveObject, assetID: String) async -> UIImage? {
        if let cached = readyCover(for: object) { return cached }
        let key = cacheKey(for: object)
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let asset = fetch.firstObject else { return nil }
        let request = LocalPhotoCover()
        let image = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in request.start(asset, continuation: continuation) }
        } onCancel: { request.cancel() }
        if let image, !Task.isCancelled { save(image, key: key); return image }
        return nil
    }

    func thumbnail(for object: DriveObject, at url: URL?, client: DriveClient? = nil, prefetch: Bool = false) async -> UIImage? {
        if let cached = readyCover(for: object) { return cached }
        guard ["image", "video"].contains(object.previewKind) else { return nil }
        let key = cacheKey(for: object)
        if localKeys.contains(key) { return nil }
        guard !loading.contains(key), url?.isFileURL == true || (retries[key] ?? .distantPast) <= Date() else { return nil }
        loading.insert(key)
        defer { loading.remove(key) }
        let image: UIImage?
        if let url, url.isFileURL {
            image = await Self.preview(at: url, kind: object.previewKind)
        } else {
            // Visible rows go ahead of speculative neighbors. Uploads own
            // the connection; local decoding can still run alongside them.
            if !prefetch { visibleRequests += 1 }
            defer { if !prefetch { visibleRequests -= 1 } }
            while activeDownloads >= 2 || transfersActive || (prefetch && visibleRequests > 0) {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
            }
            if let cached = readyCover(for: object) { return cached }
            guard !Task.isCancelled, let client else { return nil }
            activeDownloads += 1
            defer { activeDownloads -= 1 }
            if object.previewKind == "image" {
                image = await partialImage(of: object, client: client, byteLimit: prefetch ? 512 * 1024 : 2 * 1024 * 1024)
            } else {
                image = await Self.partialVideo(of: object, client: client, byteLimit: prefetch ? 512 * 1024 : 2 * 1024 * 1024)
            }
        }
        guard let image, !Task.isCancelled else {
            if !Task.isCancelled && !transfersActive && !prefetch { retries[key] = Date().addingTimeInterval(60) }
            return nil
        }
        save(image, key: key)
        return image
    }

    private func partialImage(of object: DriveObject, client: DriveClient, byteLimit: Int) async -> UIImage? {
        guard object.size > 0 else { return nil }
        let source = CGImageSourceCreateIncremental(nil)
        var bytes = Data()
        let limit = min(object.size, Int64(byteLimit))
        while Int64(bytes.count) < limit && !Task.isCancelled && !transfersActive {
            let count = min(Int64(128 * 1024), limit - Int64(bytes.count))
            guard let part = try? await client.readPreviewRange(object.readPath, offset: Int64(bytes.count), count: count),
                  !part.isEmpty, part.count <= Int(count) else { return nil }
            bytes.append(part)
            CGImageSourceUpdateData(source, bytes as CFData, Int64(bytes.count) == object.size)
            var options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.pixelSize,
            ]
            // Prefer an embedded preview. Do not cache a partially decoded
            // original with blank rows as if it were a complete thumbnail.
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return UIImage(cgImage: image) }
            if CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete {
                options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
                if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return UIImage(cgImage: image) }
            }
        }
        // Some formats need more than a prefix. Keep the icon rather than
        // silently turning a cover request into a full original download.
        return nil
    }

    private nonisolated static func partialVideo(of object: DriveObject, client: DriveClient, byteLimit: Int) async -> UIImage? {
        let loader = PreviewResourceLoader(object: object, client: client, byteLimit: byteLimit)
        let asset = AVURLAsset(url: URL(string: "lifedrive-preview://media/" + UUID().uuidString)!)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        defer { loader.cancel() }
        return await videoFrame(asset: asset)
    }

    private nonisolated static func preview(at url: URL, kind: String) async -> UIImage? {
        // Inspect image bytes as well as the declared media type/extension.
        if let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.pixelSize,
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

/// AVFoundation chooses the needed header/sample ranges. Charge every fetched
/// byte to one small budget; never allow its "all data to end" request to
/// download the movie or populate the offline cache.
private actor PreviewRangeBudget {
    let client: DriveClient
    let object: DriveObject
    private var remaining: Int

    init(object: DriveObject, client: DriveClient, byteLimit: Int) { self.object = object; self.client = client; remaining = byteLimit }

    func read(offset: Int64, count: Int) async throws -> Data {
        try Task.checkCancellation()
        guard await ThumbnailStore.shared.remotePreviewsAllowed() else { throw CancellationError() }
        guard offset >= 0, offset < object.size, remaining > 0 else { throw CancellationError() }
        let length = min(count, remaining, 256 * 1024, Int(min(object.size - offset, Int64(Int.max))))
        guard length > 0 else { throw CancellationError() }
        remaining -= length
        let data = try await client.readPreviewRange(object.readPath, offset: offset, count: Int64(length))
        guard !data.isEmpty, data.count <= length else { throw CancellationError() }
        return data
    }
}

private final class PreviewResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "LifeDrive.preview-ranges", qos: .utility)
    private let object: DriveObject
    private let budget: PreviewRangeBudget
    private var work: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var cancelled = false

    init(object: DriveObject, client: DriveClient, byteLimit: Int) {
        self.object = object
        budget = PreviewRangeBudget(object: object, client: client, byteLimit: byteLimit)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !cancelled else { request.finishLoading(with: CancellationError()); return false }
        if let info = request.contentInformationRequest {
            info.contentLength = object.size
            info.isByteRangeAccessSupported = true
            info.contentType = (UTType(mimeType: object.mediaType) ?? UTType(filenameExtension: (object.displayName as NSString).pathExtension) ?? .movie).identifier
        }
        guard let dataRequest = request.dataRequest else { request.finishLoading(); return true }
        let key = ObjectIdentifier(request)
        work[key] = Task { [self] in
            do {
                var offset = max(dataRequest.requestedOffset, dataRequest.currentOffset)
                let end = dataRequest.requestsAllDataToEndOfResource ? object.size : min(object.size, dataRequest.requestedOffset + Int64(dataRequest.requestedLength))
                while offset < end {
                    try Task.checkCancellation()
                    let bytes = try await budget.read(offset: offset, count: Int(min(end - offset, 256 * 1024)))
                    let delivered = await withCheckedContinuation { continuation in
                        queue.async {
                            guard !self.cancelled, !request.isCancelled else { continuation.resume(returning: false); return }
                            dataRequest.respond(with: bytes)
                            continuation.resume(returning: true)
                        }
                    }
                    guard delivered else { throw CancellationError() }
                    offset += Int64(bytes.count)
                }
                finish(request, error: nil)
            } catch { finish(request, error: error) }
        }
        return true
    }

    private func finish(_ request: AVAssetResourceLoadingRequest, error: Error?) {
        queue.async {
            self.work[ObjectIdentifier(request)] = nil
            guard !self.cancelled, !request.isCancelled else { return }
            if let error { request.finishLoading(with: error) } else { request.finishLoading() }
        }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        work.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    func cancel() {
        queue.async {
            self.cancelled = true
            self.work.values.forEach { $0.cancel() }
            self.work.removeAll()
        }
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
