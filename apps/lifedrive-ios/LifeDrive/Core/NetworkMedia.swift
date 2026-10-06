import AVFoundation
import ImageIO
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

extension NetworkEntry {
    var contentType: UTType { UTType(filenameExtension: (name as NSString).pathExtension) ?? .data }
    var isImage: Bool { contentType.conforms(to: .image) }
    var isVideo: Bool { contentType.conforms(to: .movie) || ["mkv", "webm", "avi"].contains((name as NSString).pathExtension.lowercased()) }
    var isAudio: Bool { contentType.conforms(to: .audio) }
    var symbol: String { folder ? "folder.fill" : isImage ? "photo" : isVideo ? "play.rectangle" : isAudio ? "waveform" : contentType.conforms(to: .pdf) ? "doc.richtext" : "doc" }
}

/// Immutable file identity plus the enrolled client. Each read checks that the
/// UI still belongs to the same account, and the node checks share permissions.
@MainActor
final class NetworkMediaSource: Identifiable {
    let id = UUID()
    let entry: NetworkEntry
    let drive: NetworkDrive
    let scope: String
    let client: DriveClient
    private weak var model: AppModel?
    private var chunks: [Int64: Data] = [:]
    private var order: [Int64] = []

    init(entry: NetworkEntry, drive: NetworkDrive, model: AppModel, client: DriveClient) {
        self.entry = entry; self.drive = drive; self.model = model; self.client = client
        scope = model.identity?.cacheIdentity ?? ""
    }
    var cacheKey: String { [scope, drive.id, entry.path, entry.version].joined(separator: "\u{0}") }
    func call(_ op: String, _ extra: [String: String] = [:]) async throws -> [String: HproseValue] {
        try Task.checkCancellation()
        guard !scope.isEmpty, model?.identity?.cacheIdentity == scope else { throw CancellationError() }
        var values = extra
        values["id"] = drive.id; values["path"] = entry.path; values["version"] = entry.version
        let reply = try await client.householdCall(op, values)
        try Task.checkCancellation()
        guard model?.identity?.cacheIdentity == scope else { throw CancellationError() }
        return reply
    }
    func read(offset: Int64, count: Int) async throws -> Data {
        try Task.checkCancellation()
        guard model?.identity?.cacheIdentity == scope else { throw CancellationError() }
        guard offset >= 0, offset <= entry.size, count > 0 else { throw HproseError.malformedResponse }
        if offset == entry.size { return Data() }
        let length = min(count, 524288, Int(min(entry.size - offset, Int64(Int.max))))
        if let cached = chunks[offset], cached.count >= length { return Data(cached.prefix(length)) }
        let result = try await call("network.read", ["offset": String(offset), "count": String(length)])
        guard let encoded = result["data"]?.stringValue, let data = Data(base64Encoded: encoded),
              result["size"]?.intValue == entry.size, !data.isEmpty, data.count <= length else {
            throw HouseholdError(L("The file changed. Refresh the folder and download again."))
        }
        if chunks[offset] == nil { order.append(offset) }
        chunks[offset] = data
        while order.count > 16 { chunks.removeValue(forKey: order.removeFirst()) }
        return data
    }
    func child(_ entry: NetworkEntry) -> NetworkMediaSource? {
        guard let model, model.identity?.cacheIdentity == scope else { return nil }
        return NetworkMediaSource(entry: entry, drive: drive, model: model, client: client)
    }
}

/// ImageIO retains incremental decoder state off the UI thread. A small embedded
/// preview appears first; subsequent image scans replace it as bytes arrive.
actor NetworkImageDecoder {
    private let source = CGImageSourceCreateIncremental(nil)
    private var bytes = Data()
    func append(_ part: Data, final: Bool, pixels: Int) -> UIImage? {
        bytes.append(part)
        CGImageSourceUpdateData(source, bytes as CFData, final)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true]
        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: image)
        }
        if !final, bytes.count <= 1024 * 1024, let embedded = EmbeddedImagePreview.jpeg(in: bytes),
           let embeddedSource = CGImageSourceCreateWithData(embedded as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(embeddedSource, 0, options as CFDictionary) {
            let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = (values?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let orientations: [UIImage.Orientation] = [.up, .upMirrored, .down, .downMirrored, .leftMirrored, .right, .rightMirrored, .left]
            return UIImage(cgImage: image, scale: 1, orientation: orientations[max(1, min(8, orientation)) - 1])
        }
        return nil
    }
}

/// Kept by the browser, never globally across accounts. Limit thumbnail work so
/// background cells cannot occupy all of the node's SMB connections.
@MainActor
final class NetworkPreviewStore: ObservableObject {
    private let images = NSCache<NSString, UIImage>()
    private var unavailable: Set<String> = []
    private var active = 0
    init() { images.totalCostLimit = 16 * 1024 * 1024; images.countLimit = 160 }
    func cached(_ source: NetworkMediaSource) -> UIImage? { images.object(forKey: source.cacheKey as NSString) }
    func clear() { images.removeAllObjects(); unavailable = [] }
    func preview(_ source: NetworkMediaSource) async -> UIImage? {
        if let image = cached(source) { return image }
        if unavailable.contains(source.cacheKey) { return nil }
        while active >= 2 {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return nil }
        }
        guard !Task.isCancelled else { return nil }
        if let image = cached(source) { return image }
        active += 1
        defer { active -= 1 }
        var result: UIImage?
        do {
            var media = source
            if source.entry.folder {
                let reply = try await source.call("network.browse")
                let children = (reply["entries"]?.listValue ?? []).map(NetworkEntry.init)
                guard let first = children.first(where: { !$0.name.hasPrefix(".") && !$0.folder && ($0.isImage || $0.isVideo) }),
                      let child = source.child(first) else { return nil }
                media = child
            }
            if media.entry.isImage && media.entry.size > 0 {
                let part = try await media.read(offset: 0, count: 65536)
                result = await NetworkImageDecoder().append(part, final: Int64(part.count) == media.entry.size, pixels: 160)
            }
            if result == nil && (media.entry.isImage || media.entry.isVideo) {
                let reply = try await media.call("network.preview")
                if let encoded = reply["data"]?.stringValue, let data = Data(base64Encoded: encoded) { result = UIImage(data: data) }
            }
            if result == nil && !media.entry.isVideo && !media.entry.isAudio && !media.entry.folder && media.entry.size > 0 && media.entry.size <= 2 * 1024 * 1024 {
                result = try await documentPreview(media)
            }
            try Task.checkCancellation()
            if let result { images.setObject(result, forKey: source.cacheKey as NSString, cost: Int(result.size.width * result.size.height * 4)) }
            else { unavailable.insert(source.cacheKey) }
        } catch {}
        return result
    }
    private func documentPreview(_ source: NetworkMediaSource) async throws -> UIImage? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("network-cover-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(source.entry.name)
        var data = Data()
        while data.count < source.entry.size {
            data.append(try await source.read(offset: Int64(data.count), count: 524288))
        }
        try data.write(to: file, options: .completeFileProtection)
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 160, height: 160), scale: 1, representationTypes: .thumbnail)
        return try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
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
                        let bytes = try await source.read(offset: offset, count: Int(min(end - offset, 524288)))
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
