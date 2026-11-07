import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

extension NetworkEntry {
    var contentType: UTType { UTType(filenameExtension: (name as NSString).pathExtension) ?? .data }
    var isImage: Bool { contentType.conforms(to: .image) || driveKind(for: name) == "image" }
    var isVideo: Bool { contentType.conforms(to: .movie) || driveKind(for: name) == "video" }
    var isAudio: Bool { contentType.conforms(to: .audio) }
    var symbol: String { folder ? "folder.fill" : isImage ? "photo" : isVideo ? "play.rectangle" : isAudio ? "waveform" : contentType.conforms(to: .pdf) ? "doc.richtext" : "doc" }
}

/// How much one shared-drive read may carry, as the node announces it (`max_read` in its list and
/// browse replies). Every request passes through the node's interpreter one at a time, so fewer,
/// larger reads are what makes a file fast. Until the node has said, reads keep to 512 KiB.
enum NetworkReadLimit {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored = 524_288
    static var value: Int { lock.lock(); defer { lock.unlock() }; return stored }
    static func learn(_ reply: [String: HproseValue]) {
        guard let announced = reply["max_read"]?.intValue, announced >= 65_536 else { return }
        lock.lock(); stored = Int(min(announced, 16 * 1024 * 1024)); lock.unlock()
    }
}

/// Immutable file identity plus the enrolled client. Each read checks that the
/// UI still belongs to the same account, and the node checks share permissions.
@MainActor
final class NetworkMediaSource: Identifiable {
    let id = UUID()
    let entry: NetworkEntry
    let drive: NetworkDrive
    let scope: String
    let client: DriveClient?
    private let publicRead: ((Int64, Int) async throws -> Data)?
    private let publicThumbnail: (() async throws -> NodeThumbnail)?
    private weak var model: AppModel?
    private var cacheLease: MediaCacheLease?
    var contentKey: DownloadedContentCache.Key {
        .init(scope: scope, drive: drive.id, path: entry.path, version: entry.version, size: entry.size, name: entry.name)
    }

    init(entry: NetworkEntry, drive: NetworkDrive, model: AppModel, client: DriveClient) {
        self.entry = entry; self.drive = drive; self.model = model; self.client = client
        scope = model.identity?.cacheIdentity ?? ""
        publicRead = nil
        publicThumbnail = nil
    }
    init(entry: NetworkEntry, share: SharedMediaClient) {
        self.entry = entry; client = nil; model = nil
        drive = NetworkDrive(.map(["id": .string(share.scope), "name": .string(share.name)]))
        scope = share.scope
        publicRead = { offset, count in try await share.read(entry, offset: offset, count: count) }
        publicThumbnail = { try await share.nodeThumbnail(entry) }
    }
    var cacheKey: String { [scope, drive.id, entry.path, entry.version].joined(separator: "\u{0}") }
    func discardBufferedReads() { cacheLease = nil }
    /// The sendable ask for one window of covers. Its group carries the window
    /// id so these asks never share a batch with a visible cell's, and the ask
    /// travels as `warm=1`: the node makes these behind the covers on screen,
    /// and never drops them when the window moves.
    func warmSource(window id: String) -> ThumbnailSource? {
        guard let client else { return nil }
        let driveID = drive.id
        return ThumbnailSource(group: "network-warm|\(scope)|\(driveID)|\(id)", checksContentID: false,
            send: { items in
                try await client.householdCall("network.previews", ["id": driveID, "items": ThumbnailBatcher.json(items), "warm": "1"])["thumbnails"]?.listValue ?? []
            },
            single: { item in
                try NodeThumbnail.parse(try await client.householdCall("network.preview", ["id": driveID, "path": item.path, "version": item.contentID]))
            })
    }
    /// The node's thumbnail for this file: the same batched request a personal file uses.
    func nodeThumbnail() async throws -> NodeThumbnail {
        try Task.checkCancellation()
        if let publicThumbnail { return try await publicThumbnail() }
        guard !scope.isEmpty, model?.identity?.cacheIdentity == scope else { throw CancellationError() }
        guard let client else { return .unavailable }
        let (drive, entry) = (self.drive, self.entry)
        let source = ThumbnailSource(group: "network|\(scope)|\(drive.id)", checksContentID: false,
            send: { items in
                try await client.householdCall("network.previews", ["id": drive.id, "items": ThumbnailBatcher.json(items)])["thumbnails"]?.listValue ?? []
            },
            single: { item in
                try NodeThumbnail.parse(try await client.householdCall("network.preview", ["id": drive.id, "path": item.path, "version": item.contentID]))
            })
        let result = try await ThumbnailBatcher.shared.request(source, ThumbnailItem(path: entry.path, contentID: entry.version))
        try Task.checkCancellation()
        guard model?.identity?.cacheIdentity == scope else { throw CancellationError() }
        return result
    }
    func call(_ op: String, _ extra: [String: String] = [:]) async throws -> [String: HproseValue] {
        try Task.checkCancellation()
        guard !scope.isEmpty, model?.identity?.cacheIdentity == scope else { throw CancellationError() }
        var values = extra
        values["id"] = drive.id; values["path"] = entry.path; values["version"] = entry.version
        guard let client else { throw CancellationError() }
        let reply = try await client.householdCall(op, values)
        try Task.checkCancellation()
        guard model?.identity?.cacheIdentity == scope else { throw CancellationError() }
        return reply
    }
    func read(offset: Int64, count: Int) async throws -> Data {
        try Task.checkCancellation()
        if let publicRead {
            guard offset >= 0, offset < entry.size, count > 0 else { throw HproseError.malformedResponse }
            let length = min(count, NetworkReadLimit.value, Int(entry.size - offset))
            let cache = DownloadedContentCache.shared
            if cacheLease == nil { cacheLease = await cache.lease(contentKey) }
            if let bytes = await cache.read(contentKey, offset: offset, count: length) { return bytes }
            let generation = await cache.generation
            let bytes = try await publicRead(offset, length)
            await cache.write(bytes, key: contentKey, offset: offset, generation: generation)
            return bytes
        }
        guard model?.identity?.cacheIdentity == scope else { throw CancellationError() }
        guard offset >= 0, offset <= entry.size, count > 0 else { throw HproseError.malformedResponse }
        let cache = DownloadedContentCache.shared
        if cacheLease == nil { cacheLease = await cache.lease(contentKey) }
        let generation = await cache.generation
        if offset == entry.size {
            if entry.size == 0 { await cache.write(Data(), key: contentKey, offset: 0, generation: generation) }
            return Data()
        }
        let length = min(count, NetworkReadLimit.value, Int(min(entry.size - offset, Int64(Int.max))))
        if let cached = await cache.read(contentKey, offset: offset, count: length) {
            try Task.checkCancellation()
            guard model?.identity?.cacheIdentity == scope else { throw CancellationError() }
            return cached
        }
        let result = try await call("network.read", ["offset": String(offset), "count": String(length)])
        guard let encoded = result["data"]?.stringValue, let data = Data(base64Encoded: encoded),
              result["size"]?.intValue == entry.size, !data.isEmpty, data.count <= length else {
            throw HouseholdError(L("The file changed. Refresh the folder and download again."))
        }
        await cache.write(data, key: contentKey, offset: offset, generation: generation)
        return data
    }

}

/// ImageIO retains incremental decoder state off the UI thread. A small embedded
/// preview appears first; subsequent image scans replace it as bytes arrive.
actor NetworkImageDecoder {
    private let source = CGImageSourceCreateIncremental(nil)
    private var bytes = Data()
    /// A baseline JPEG decodes top-down, so a partial scan is one strip of picture and
    /// black below it. Only a progressive JPEG gives a usable whole-frame preview, so
    /// until the file is known to be one the caller keeps the cover and the embedded preview.
    private var progressive = false
    func append(_ part: Data, final: Bool, pixels: Int) -> UIImage? {
        bytes.append(part)
        if !progressive && !final { progressive = Self.isProgressiveJPEG(bytes) }
        CGImageSourceUpdateData(source, bytes as CFData, final)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true]
        if !final, bytes.count <= 1024 * 1024,
           let embedded = ThumbnailStore.embeddedImage(in: bytes) { return embedded }
        // Partial scans are transient fullscreen frames only, never list covers.
        if final && CGImageSourceGetStatusAtIndex(source, 0) != .statusComplete { return nil }
        if !final && !progressive { return nil }
        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: image)
        }
        return nil
    }

    /// True once the start marker of a progressive (SOF2) JPEG is seen; false for baseline or unknown.
    private static func isProgressiveJPEG(_ data: Data) -> Bool {
        guard data.count > 4, data[0] == 0xFF, data[1] == 0xD8 else { return false }
        var index = 2
        while index + 4 <= data.count, data[index] == 0xFF {
            let marker = data[index + 1]
            if marker == 0xC2 { return true }
            if marker == 0xC0 || marker == 0xC1 || marker == 0xDA { return false }
            index += 2 + Int(data[index + 2]) << 8 + Int(data[index + 3])
        }
        return false
    }
}

/// Kept by the browser, never globally across accounts. Limit thumbnail work so
/// background cells cannot occupy all of the node's SMB connections.
@MainActor
final class NetworkPreviewStore: ObservableObject {
    @Published private(set) var revision = 0
    private let images = NSCache<NSString, UIImage>()
    private var originals: Set<String> = []
    private var unavailable: Set<String> = []
    private var generation = 0
    private var accessed: [String: Date] = [:]
    init() { images.totalCostLimit = 16 * 1024 * 1024; images.countLimit = 160 }
    func cached(_ source: NetworkMediaSource) -> UIImage? {
        if Date().timeIntervalSince(accessed[source.cacheKey] ?? .distantPast) > CacheRetention.lifetime {
            images.removeObject(forKey: source.cacheKey as NSString)
            accessed[source.cacheKey] = nil
            return nil
        }
        let image = images.object(forKey: source.cacheKey as NSString)
        if image != nil {
            accessed[source.cacheKey] = Date()
            Task { await DownloadedContentCache.shared.touch(source.contentKey) }
        }
        return image
    }
    func clear() { generation += 1; images.removeAllObjects(); unavailable = []; accessed = [:]; originals = []; revision += 1 }
    /// One ask, together and in this array's order, for covers of files not
    /// all on screen yet — the visible window first, then one screen further
    /// in the scroll direction. Ready answers are cached, so a cell scrolling
    /// in shows at once; pending ones are not polled here, because the cell
    /// asks again itself and the node is already making them.
    func warm(_ sources: [NetworkMediaSource], window id: String) async {
        guard !sources.isEmpty, let source = sources.first?.warmSource(window: id) else { return }
        let asked = sources.map { (key: $0.cacheKey, item: ThumbnailItem(path: $0.entry.path, contentID: $0.entry.version)) }
        let expected = generation
        let answers = await withTaskGroup(of: (String, Data?).self) { group in
            for entry in asked {
                group.addTask {
                    guard case .ready(let data)? = try? await ThumbnailBatcher.shared.request(source, entry.item) else { return (entry.key, nil) }
                    return (entry.key, data)
                }
            }
            var collected: [(String, Data?)] = []
            for await answer in group { collected.append(answer) }
            return collected
        }
        guard expected == generation, !Task.isCancelled else { return }
        for (key, data) in answers {
            guard let data, let image = ThumbnailStore.imagePreview(in: data) else { continue }
            images.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 4))
            accessed[key] = Date()
        }
    }
    func rememberOriginal(_ image: UIImage, for source: NetworkMediaSource) async {
        let expectedGeneration = generation
        let cacheGeneration = await DownloadedContentCache.shared.generation
        let cover = await image.byPreparingThumbnail(ofSize: CGSize(width: 480, height: 480)) ?? image
        guard generation == expectedGeneration, !Task.isCancelled else { return }
        images.setObject(cover, forKey: source.cacheKey as NSString, cost: Int(cover.size.width * cover.size.height * 4))
        originals.insert(source.cacheKey); unavailable.remove(source.cacheKey); accessed[source.cacheKey] = Date(); revision += 1
        if let data = cover.jpegData(compressionQuality: 0.8) {
            await DownloadedContentCache.shared.savePreview(data, key: source.contentKey, generation: cacheGeneration)
        }
    }
    func preview(_ source: NetworkMediaSource) async -> UIImage? {
        guard !source.entry.folder, source.entry.isImage || source.entry.isVideo else { return nil }
        let expectedGeneration = generation
        if source.entry.isImage, !originals.contains(source.cacheKey) {
            let cache = DownloadedContentCache.shared
            let lease = await cache.lease(source.contentKey)
            defer { withExtendedLifetime(lease) {} }
            if let file = await cache.completedFile(source.contentKey),
               let image = await ThumbnailStore.preview(at: file, kind: "image"), expectedGeneration == generation {
                await rememberOriginal(image, for: source)
                return cached(source)
            }
        }
        if let image = cached(source) { return image }
        if unavailable.contains(source.cacheKey) { return nil }
        guard !Task.isCancelled else { return nil }
        let cache = DownloadedContentCache.shared
        let generation = await cache.generation
        let lease = await cache.lease(source.contentKey)
        defer { withExtendedLifetime(lease) {} }
        if let data = await cache.preview(source.contentKey), let image = ThumbnailStore.imagePreview(in: data) {
            guard expectedGeneration == self.generation, !Task.isCancelled else { return nil }
            images.setObject(image, forKey: source.cacheKey as NSString)
            accessed[source.cacheKey] = Date()
            return image
        }
        var result: UIImage?
        do {
            if source.entry.isImage || source.entry.isVideo {
                // The node's thumbnail first, asked together with the other covers on screen and
                // before waiting for a transfer slot: one small reply, and the node uses the photo's
                // embedded preview itself. A failed request ends this attempt and is retried later;
                // it never becomes a whole-file download.
                // A queued preview is not an unsupported format. Keep asking while this
                // cell is visible instead of downloading the RAW original as a fallback.
                var waiting = true
                while waiting {
                    switch try await source.nodeThumbnail() {
                    case .ready(let data):
                        result = ThumbnailStore.imagePreview(in: data)
                        waiting = false
                    case .pending(let delay):
                        try await Task.sleep(for: .seconds(delay))
                    case .unavailable:
                        waiting = false
                    }
                    try Task.checkCancellation()
                    guard expectedGeneration == self.generation else { return nil }
                }
            }
            // No original-file reads for list or grid covers.
            try Task.checkCancellation()
            guard expectedGeneration == self.generation else { return nil }
            if let result {
                if originals.contains(source.cacheKey) { return cached(source) }
                accessed[source.cacheKey] = Date()
                images.setObject(result, forKey: source.cacheKey as NSString, cost: Int(result.size.width * result.size.height * 4))
                if let data = result.jpegData(compressionQuality: 0.8) {
                    await cache.savePreview(data, key: source.contentKey, generation: generation)
                }
            }
            else { unavailable.insert(source.cacheKey) }
        } catch {}
        return result
    }

}

/// Native playback asks only for the byte ranges it needs, including after a
/// seek. No whole-file download or public SMB URL is given to AVFoundation.
final class NetworkVideoLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "LifeDrive.network-video")
    let source: NetworkMediaSource
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var cancelled = false
    init(source: NetworkMediaSource) { self.source = source }
    @MainActor func asset() -> AVURLAsset {
        let ext = (source.entry.name as NSString).pathExtension
        let asset = AVURLAsset(url: URL(string: "lifedrive-network://video/\(source.id.uuidString).\(ext)")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !cancelled else { request.finishLoading(with: CancellationError()); return false }
        let key = ObjectIdentifier(request)
        requests[key] = Task {
            do {
                let entry = source.entry
                let ready: (Int64, Int64)? = await withCheckedContinuation { continuation in
                    queue.async {
                        guard !self.cancelled, !request.isCancelled else { continuation.resume(returning: nil); return }
                        if let info = request.contentInformationRequest {
                            info.contentLength = entry.size
                            info.contentType = entry.contentType.identifier
                            info.isByteRangeAccessSupported = true
                        }
                        guard let data = request.dataRequest else { request.finishLoading(); continuation.resume(returning: nil); return }
                        let offset = max(data.currentOffset, data.requestedOffset)
                        let end = data.requestsAllDataToEndOfResource ? entry.size : min(entry.size, data.requestedOffset + Int64(data.requestedLength))
                        continuation.resume(returning: (offset, end))
                    }
                }
                if let (start, end) = ready {
                    var offset = start
                    while offset < end {
                        try Task.checkCancellation()
                        let bytes = try await source.read(offset: offset, count: Int(min(end - offset, Int64(min(NetworkReadLimit.value, 2 * 1024 * 1024)))))
                        let accepted = await withCheckedContinuation { continuation in
                            queue.async {
                                guard !self.cancelled, !request.isCancelled else { continuation.resume(returning: false); return }
                                request.dataRequest?.respond(with: bytes)
                                continuation.resume(returning: true)
                            }
                        }
                        guard accepted else { throw CancellationError() }
                        offset += Int64(bytes.count)
                    }
                    finish(request, error: nil)
                } else { queue.async { self.requests[key] = nil } }
            } catch { finish(request, error: error) }
        }
        return true
    }
    private func finish(_ request: AVAssetResourceLoadingRequest, error: Error?) {
        queue.async {
            self.requests[ObjectIdentifier(request)] = nil
            guard !self.cancelled, !request.isCancelled else { return }
            if let error { request.finishLoading(with: error) } else { request.finishLoading() }
        }
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        requests.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }
    func cancel() {
        queue.async {
            self.cancelled = true
            self.requests.values.forEach { $0.cancel() }
            self.requests = [:]
        }
    }
}
