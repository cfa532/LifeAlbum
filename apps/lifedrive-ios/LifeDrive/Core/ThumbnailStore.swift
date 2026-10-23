import AVFoundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// Small derivatives and downloaded original ranges use the shared disk policy.
actor ThumbnailStore {
    static let shared = ThumbnailStore()
    private static let pixelSize: CGFloat = 160
    private let cache = NSCache<NSString, UIImage>()
    private let diskRoot: URL
    private var generation = 0
    private var loading: Set<String> = []
    private var retries: [String: Date] = [:]
    private var activeDownloads = 0
    private var activeVideos = 0
    private var visibleRequests = 0
    private var transfersActive = false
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

    private func save(_ image: UIImage, key: String) {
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
        if FileManager.default.fileExists(atPath: diskRoot.path) {
            try FileManager.default.removeItem(at: diskRoot)
        }
        try FileManager.default.createDirectory(at: diskRoot, withIntermediateDirectories: true)
    }

    func remotePreviewsAllowed(prefetch: Bool = false) -> Bool { !prefetch || !transfersActive }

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
        guard object.previewKind == "image", readyCover(for: object) == nil else { return }
        let key = cacheKey(for: object)
        let expectedGeneration = generation
        let expectedScope = HouseholdStore.cacheKey("media")
        let size = CGSize(width: Self.pixelSize, height: Self.pixelSize)
        let prepared = await image.byPreparingThumbnail(ofSize: size)
        let thumbnail = prepared ?? Self.rasterThumbnail(image, size: size)
        guard expectedGeneration == generation,
              expectedScope == HouseholdStore.cacheKey("media") else { return }
        save(thumbnail, key: key)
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

    func thumbnail(for object: DriveObject, at url: URL?, client: DriveClient? = nil, prefetch: Bool = false) async -> UIImage? {
        let expectedGeneration = generation
        if let cached = readyCover(for: object) { return cached }
        guard ["image", "video"].contains(object.previewKind) else { return nil }
        let key = cacheKey(for: object)
        if localKeys.contains(key) { return nil }
        guard !loading.contains(key), url?.isFileURL == true || (retries[key] ?? .distantPast) <= Date() else { return nil }
        loading.insert(key)
        defer { loading.remove(key) }
        let image: UIImage?
        var retryDelay: TimeInterval = 60
        if let url, url.isFileURL {
            image = await Self.preview(at: url, kind: object.previewKind)
        } else {
            // Keep one foreground preview lane available during uploads.
            // Only speculative neighbors wait for the backup pass to finish.
            if !prefetch { visibleRequests += 1 }
            defer { if !prefetch { visibleRequests -= 1 } }
            let isVideo = object.previewKind == "video"
            // A visible cover asks the node first, batched with the others on screen, before it
            // waits for a download slot: the answer is one small reply, not a transfer. A failed
            // request retries later; it never turns into a download.
            var nodeTried = false
            if !prefetch, let client {
                do {
                    switch try await client.nodeThumbnail(for: object) {
                    case .ready(let data):
                        if let poster = Self.imagePreview(in: data), expectedGeneration == generation {
                            save(poster, key: key)
                            return poster
                        }
                    case .pending(let wait):
                        retries[key] = Date().addingTimeInterval(wait)
                        return nil
                    case .unavailable: break
                    }
                } catch {
                    if !Task.isCancelled { retries[key] = Date().addingTimeInterval(60) }
                    return nil
                }
                nodeTried = true
            }
            while activeDownloads >= (transfersActive ? 1 : 4) || (isVideo && activeVideos >= 1) || (prefetch && (transfersActive || visibleRequests > 0)) {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
            }
            if let cached = readyCover(for: object) { return cached }
            guard !Task.isCancelled, expectedGeneration == generation, let client else { return nil }
            activeDownloads += 1
            if isVideo { activeVideos += 1 }
            defer { activeDownloads -= 1; if isVideo { activeVideos -= 1 } }
            if object.previewKind == "image" {
                let remote = await remoteImage(of: object, client: client, prefetch: prefetch, nodeTried: nodeTried)
                image = remote.image
                if let wait = remote.retryAfter { retryDelay = wait }
            } else {
                // The node's ffmpeg poster covers what a 2 MiB AVFoundation read
                // cannot: an index or first frame beyond the budget, and MKV/WebM/AVI.
                // Android and the browser use only this poster. A poster the node is
                // still making is awaited, not replaced by a second download.
                let node = nodeTried ? (image: nil as UIImage?, pending: false, retryAfter: 300.0) : await Self.nodeThumbnail(of: object, client: client)
                if let poster = node.image {
                    image = poster
                } else if node.pending {
                    image = nil
                    retryDelay = node.retryAfter
                } else {
                    image = await Self.partialVideo(of: object, client: client, byteLimit: prefetch ? 512 * 1024 : 2 * 1024 * 1024, prefetch: prefetch)
                }
            }
        }
        guard expectedGeneration == generation else { return nil }
        guard let image, !Task.isCancelled else {
            if !Task.isCancelled && !prefetch { retries[key] = Date().addingTimeInterval(retryDelay) }
            return nil
        }
        save(image, key: key)
        return image
    }

    /// A cover for a photo: the node's thumbnail, made once on first view and kept (it
    /// uses the original's embedded preview when there is one). Only when the node cannot
    /// decode the format are the embedded preview and then the whole original read here. `retryAfter` is set when
    /// the node is still making it.
    private func remoteImage(of object: DriveObject, client: DriveClient, prefetch: Bool, nodeTried: Bool) async -> (image: UIImage?, retryAfter: TimeInterval?) {
        let expectedGeneration = generation
        guard object.size > 0 else { return (nil, nil) }
        if let cached = await FileCache.shared.completedCopy(of: object) {
            return (await Self.preview(at: cached, kind: "image"), nil)
        }
        let expectedScope = HouseholdStore.cacheKey("media")
        // The node first: a stored thumbnail costs one small reply, and the node reads
        // the original's embedded preview itself. A failed request retries later; it never
        // turns into a whole-file download.
        if !nodeTried {
            do {
                switch try await client.nodeThumbnail(for: object) {
                case .ready(let data): if let image = Self.imagePreview(in: data) { return (image, nil) }
                case .pending(let wait): return (nil, wait)
                case .unavailable: break
                }
            } catch { return (nil, Task.isCancelled ? nil : 60) }
        }
        // A JPEG/PNG/HEIC is not guaranteed to contain an embedded thumbnail.
        // For visible photos, finish a temporary original when necessary, then
        // decode a small derivative and retain the complete original for opening.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifedrive-preview-\(UUID())", isDirectory: true)
        let file = directory.appendingPathComponent("image")
        defer { try? FileManager.default.removeItem(at: directory) }
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return (nil, nil) }
        guard FileManager.default.createFile(atPath: file.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: file) else { return (nil, nil) }
        defer { try? handle.close() }
        var prefix = Data()
        var offset: Int64 = 0
        let limit = prefetch ? min(object.size, 512 * 1024) : object.size
        while offset < limit && !Task.isCancelled && (!prefetch || !transfersActive) {
            // A small first request finds embedded previews quickly: a JPEG's
            // EXIF thumbnail sits in APP1, which the format caps at 64 KB (on
            // 29 of 30 camera photos measured it ended 14-53 KB in). Larger
            // subsequent ranges avoid a signed round trip for every 128 KiB.
            let count = min(offset == 0 ? 64 * 1024 : 512 * 1024, limit - offset)
            guard let part = try? await DownloadedContentCache.shared.fileRange(object, client: client, offset: offset, count: Int(count)),
                  !part.isEmpty, part.count <= Int(count) else { return (nil, nil) }
            do { try handle.write(contentsOf: part) } catch { return (nil, nil) }
            offset += Int64(part.count)
            if prefix.count < 1024 * 1024 {
                prefix.append(part)
                if let image = Self.embeddedImage(in: prefix) { return (image, nil) }
            }
        }
        guard offset == object.size, !Task.isCancelled else { return (nil, nil) }
        let image = await Self.preview(at: file, kind: "image")
        if image != nil, !Task.isCancelled, expectedGeneration == generation, DriveClient.validSharedCID(object.contentID) {
            await FileCache.shared.adopt(file, as: object, expectedScope: expectedScope)
        }
        return (image, nil)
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

    private nonisolated static func nodeThumbnail(of object: DriveObject, client: DriveClient) async -> (image: UIImage?, pending: Bool, retryAfter: TimeInterval) {
        guard let reply = try? await client.nodeThumbnail(for: object) else { return (nil, false, 60) }
        switch reply {
        case .ready(let data): return (imagePreview(in: data), false, 60)
        case .pending(let wait): return (nil, true, wait)
        case .unavailable: return (nil, false, 300)
        }
    }

    private nonisolated static func partialVideo(of object: DriveObject, client: DriveClient, byteLimit: Int, prefetch: Bool) async -> UIImage? {
        let loader = PreviewResourceLoader(object: object, client: client, byteLimit: byteLimit, prefetch: prefetch)
        let asset = AVURLAsset(url: URL(string: "lifedrive-preview://media/" + UUID().uuidString)!)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        defer { loader.cancel() }
        return await videoFrame(asset: asset)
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

/// AVFoundation chooses the needed header/sample ranges. Charge every fetched
/// byte to one small budget; never allow its "all data to end" request to
/// download the whole movie. Fetched ranges remain reusable in the disk cache.
private actor PreviewRangeBudget {
    let client: DriveClient
    let object: DriveObject
    let prefetch: Bool
    private var remaining: Int

    init(object: DriveObject, client: DriveClient, byteLimit: Int, prefetch: Bool) {
        self.object = object; self.client = client; remaining = byteLimit; self.prefetch = prefetch
    }

    func read(offset: Int64, count: Int) async throws -> Data {
        try Task.checkCancellation()
        guard await ThumbnailStore.shared.remotePreviewsAllowed(prefetch: prefetch) else { throw CancellationError() }
        guard offset >= 0, offset < object.size, remaining > 0 else { throw CancellationError() }
        let length = min(count, remaining, 256 * 1024, Int(min(object.size - offset, Int64(Int.max))))
        guard length > 0 else { throw CancellationError() }
        remaining -= length
        let data = try await DownloadedContentCache.shared.fileRange(object, client: client, offset: offset, count: length)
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

    init(object: DriveObject, client: DriveClient, byteLimit: Int, prefetch: Bool) {
        self.object = object
        budget = PreviewRangeBudget(object: object, client: client, byteLimit: byteLimit, prefetch: prefetch)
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
