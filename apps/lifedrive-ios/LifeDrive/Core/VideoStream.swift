import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Playing a video from the node, and keeping the bytes that go past.
///
/// Streaming and caching used to be an either/or here: `streamURL` handed
/// AVPlayer the node's `/mm/` URL, which starts a two-gigabyte film in a second
/// because Leither serves byte ranges -- but wrote nothing down, so opening the
/// same video twice fetched it twice, and the second play was as slow as the
/// first. Downloading it whole first would have fixed the second play by
/// ruining the first.
///
/// So the bytes AVPlayer asks for are fetched once and written through to
/// `FileCache` on the way past, under the same content id as everything else.
/// The first play still streams and still starts immediately; a play whose file
/// is already complete never touches the network at all.
/// What a stream has to know about a file before it can play it.
typealias Shape = (length: Int64, type: String, rangesSupported: Bool)

@MainActor
final class VideoStream: Identifiable {
    let id: String
    let asset: AVURLAsset
    /// AVAssetResourceLoader holds its delegate weakly, so the stream owns it.
    /// Nothing else does, and a released loader is a player that stalls.
    private let loader: CachingResourceLoader?
    private var cacheLease: MediaCacheLease?

    /// A video already in the file cache, played from disk.
    init(object: DriveObject, finished: URL) async {
        cacheLease = await FileCache.shared.pin(object)
        id = object.id
        asset = AVURLAsset(url: finished)
        loader = nil
    }

    init(object: DriveObject, remote: URL, nodeID: String) async {
        id = object.id
        cacheLease = await FileCache.shared.pin(object)
        if let finished = await FileCache.shared.completedCopy(of: object) {
            asset = AVURLAsset(url: finished)
            loader = nil
            return
        }
        // AVURLAsset only consults a delegate for a scheme it cannot fetch
        // itself. An http URL would go straight to the network and past the
        // cache entirely, so the real one is carried in a scheme of ours.
        guard let disguised = Self.disguise(remote),
              let store = await VideoPartialStore(object: object) else {
            asset = AVURLAsset(url: remote)
            loader = nil
            return
        }
        // Whether AVFoundation could fetch this address by itself. A household
        // file cannot be: its scheme is served by a URLProtocol on one of our
        // own sessions, which AVFoundation does not use. Handing it that URL
        // produces an asset that fails with "unsupported URL" and a player that
        // shows nothing and says nothing.
        let fetchable = remote.scheme == "http" || remote.scheme == "https"
        // Asked once, before anything is built on the answer, and kept in the
        // store so the loader does not ask again.
        let measured: Shape?
        if let remembered = await store.shape {
            measured = remembered
        } else if remote.path == "/ipfs/" + object.contentID, DriveClient.validSharedCID(object.contentID) {
            // The listing already supplies the shape of immutable CID bytes.
            measured = (object.size, UTType(mimeType: object.mediaType)?.identifier ?? UTType.data.identifier, true)
        } else {
            measured = try? await CachingResourceLoader.measure(remote: remote, declaredType: object.mediaType, nodeID: nodeID)
        }
        // Caching rests entirely on the node serving parts of a file. Without
        // that, the loader's only way to answer a request for the rest of a
        // film is to hold the whole film in memory -- for the two-gigabyte case
        // this design exists for, a crash rather than a slow play. So a node
        // that will not do ranges gets the old behaviour, straight to AVPlayer
        // and uncached, rather than a worse one.
        //
        // That is only honest for an address AVFoundation can fetch. For a
        // household file the loader is the only way bytes arrive at all, so it
        // is attached even without a measurement: it measures again per
        // request, so a probe that failed once is retried rather than becoming
        // a player that shows nothing and reports nothing.
        guard let shape = measured, shape.rangesSupported else {
            if fetchable {
                asset = AVURLAsset(url: remote)
                loader = nil
                return
            }
            let caching = CachingResourceLoader(remote: remote, store: store,
                                                declaredType: object.mediaType, nodeID: nodeID)
            asset = AVURLAsset(url: disguised)
            asset.resourceLoader.setDelegate(caching, queue: caching.queue)
            loader = caching
            return
        }
        await store.note(shape)
        let caching = CachingResourceLoader(remote: remote, store: store,
                                            declaredType: object.mediaType, nodeID: nodeID)
        asset = AVURLAsset(url: disguised)
        asset.resourceLoader.setDelegate(caching, queue: caching.queue)
        loader = caching
    }

    private static let scheme = "lifedrive-cached"

    private static func disguise(_ remote: URL) -> URL? {
        var parts = URLComponents(url: remote, resolvingAgainstBaseURL: false)
        parts?.scheme = scheme
        return parts?.url
    }
}

/// Serves AVPlayer its byte ranges, from disk where they are already known and
/// from the node where they are not, writing every fetched byte down as it goes.
///
/// Unchecked because `served` is the only mutable state and every access to it
/// is on `queue`: AVAssetResourceLoader calls its delegate on the queue given to
/// setDelegate, which is both delegate methods, and the one place a finished
/// request clears itself hops back onto it deliberately.
final class CachingResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// The queue AVFoundation is told to call this loader on, and so the queue
    /// that serialises everything below. The work itself is async and elsewhere.
    let queue = DispatchQueue(label: "lifedrive.video-loader")

    private let remote: URL
    private let nodeID: String
    private let store: VideoPartialStore
    /// What the drive said this file is, used when the node's reply does not say.
    private let declaredType: String
    private lazy var session = HouseholdStore.transport(for: remote)
    /// Keep each response bounded and cache it before serving the next span.
    /// CID ranges are served directly by Leither, outside the app interpreter.
    private static let chunk: Int64 = 1 << 20

    private var served: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(remote: URL, store: VideoPartialStore, declaredType: String, nodeID: String) {
        self.remote = remote
        self.nodeID = nodeID
        self.store = store
        self.declaredType = declaredType
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        served[key] = Task { [weak self] in
            await self?.serve(loadingRequest)
            self?.queue.async { self?.served[key] = nil }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        served[key]?.cancel()
        served[key] = nil
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) async {
        do {
            let shape = try await measure()
            if let information = request.contentInformationRequest {
                information.contentType = shape.type
                information.contentLength = shape.length
                information.isByteRangeAccessSupported = shape.rangesSupported
            }
            guard let wanted = request.dataRequest else {
                request.finishLoading()
                return
            }
            // currentOffset, not requestedOffset: AVPlayer reuses a request it
            // has already been given part of, and answering from the start
            // again would hand it the same bytes twice.
            let offset = wanted.currentOffset
            let end = wanted.requestsAllDataToEndOfResource
                ? shape.length
                : min(shape.length, wanted.requestedOffset + Int64(wanted.requestedLength))
            try await deliver(from: offset, upTo: end, to: wanted, ranged: shape.rangesSupported)
            request.finishLoading()
        } catch is CancellationError {
            // The player moved on. Nothing to report and nothing to finish.
        } catch {
            request.finishLoading(with: error)
        }
    }

    private func deliver(from offset: Int64, upTo end: Int64,
                         to request: AVAssetResourceLoadingDataRequest, ranged: Bool) async throws {
        var cursor = offset
        while cursor < end {
            try Task.checkCancellation()
            if let known = await store.read(from: cursor, limit: end - cursor), !known.isEmpty {
                request.respond(with: known)
                cursor += Int64(known.count)
                continue
            }
            // Chunking is what makes a long request answerable a piece at a
            // time. It depends entirely on the node honouring Range: against
            // one that does not, every chunk would pull the whole file and
            // throw all but a megabyte of it away, so ask once instead.
            let span = ranged ? min(Self.chunk, end - cursor) : end - cursor
            let fetched = try await fetch(from: cursor, count: span)
            guard !fetched.isEmpty else { break }
            await store.write(fetched, at: cursor)
            request.respond(with: fetched)
            cursor += Int64(fetched.count)
        }
    }

    private func fetch(from offset: Int64, count: Int64) async throws -> Data {
        var request = URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("bytes=\(offset)-\(offset + count - 1)", forHTTPHeaderField: "Range")
        let readRequest = request, transport = session
        let (data, response) = try await NodeEndpoint.of(nodeID).read(remote) { address in
            var request = readRequest
            request.url = address
            return try await transport.data(for: request)
        }
        // A node that ignored the Range answered with the whole file. Keeping
        // only the part that was asked for is what makes that survivable.
        if (response as? HTTPURLResponse)?.statusCode == 200, data.count > Int(count) {
            let start = Int(offset)
            guard start < data.count else { return Data() }
            return data.subdata(in: start..<min(data.count, start + Int(count)))
        }
        return data
    }

    /// How long the file is, what it is, and whether the node will serve parts
    /// of it. Asked once and remembered, because AVPlayer asks repeatedly.
    private func measure() async throws -> Shape {
        if let known = await store.shape { return known }
        let shape = try await Self.measure(remote: remote, declaredType: declaredType, nodeID: nodeID)
        await store.note(shape)
        return shape
    }

    /// The same question, asked before a stream has decided how to play -- see
    /// VideoStream.
    static func measure(remote: URL, declaredType: String, nodeID: String) async throws -> Shape {
        let session = HouseholdStore.transport(for: remote)
        var probe = URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData)
        probe.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let readRequest = probe
        let (bytes, response) = try await NodeEndpoint.of(nodeID).read(remote) { address in
            var request = readRequest
            request.url = address
            return try await session.bytes(for: request)
        }
        // The headers are the whole point of this call; nothing is read from
        // the body, and cancelling stops a node that answered 200 from sending
        // an entire film to answer a two-byte question.
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse else { throw HproseError.malformedResponse }

        let mime = http.value(forHTTPHeaderField: "Content-Type") ?? declaredType
        let type = UTType(mimeType: mime.split(separator: ";")[0]
            .trimmingCharacters(in: .whitespaces))?.identifier ?? mime
        let ranged = http.statusCode == 206
        let length: Int64
        if ranged, let content = http.value(forHTTPHeaderField: "Content-Range"),
           let total = content.split(separator: "/").last, let size = Int64(total) {
            length = size
        } else {
            length = http.expectedContentLength
        }
        guard length > 0 else { throw HproseError.malformedResponse }
        return (length: length, type: type, rangesSupported: ranged)
    }
}

/// The half-downloaded file and the record of which of its bytes have arrived.
///
/// An actor because AVPlayer runs several loading requests at once and they all
/// write into one file. One handle is opened for the life of the stream, so
/// promoting the finished file out from under it is harmless.
actor VideoPartialStore {
    private let object: DriveObject
    private let handle: FileHandle
    private let index: URL
    private let cacheLease: MediaCacheLease
    /// Sorted and non-overlapping, so a lookup is a scan and completion is one
    /// comparison. In practice it holds one entry, or two after a seek.
    private var held: [Range<Int64>] = []
    private(set) var shape: Shape?
    private var promoted = false

    init?(object: DriveObject) async {
        cacheLease = await FileCache.shared.pin(object)
        guard let slot = try? await FileCache.shared.partialSlot(for: object) else { return nil }
        self.object = object
        index = slot.index
        if !FileManager.default.fileExists(atPath: slot.data.path) {
            FileManager.default.createFile(atPath: slot.data.path, contents: nil)
        }
        guard let opened = try? FileHandle(forUpdating: slot.data) else { return nil }
        handle = opened
        if let record = try? Data(contentsOf: slot.index),
           let stored = try? JSONDecoder().decode(Record.self, from: record) {
            held = stored.held.map { $0.start..<$0.end }
            shape = (stored.length, stored.type, stored.rangesSupported)
        }
    }

    deinit { try? handle.close() }

    func note(_ measured: Shape) {
        shape = measured
        save()
    }

    /// The bytes already on disk at `offset`, up to `limit`, or nil if that
    /// offset has not arrived yet.
    func read(from offset: Int64, limit: Int64) -> Data? {
        guard let range = held.first(where: { $0.contains(offset) }) else { return nil }
        let count = min(limit, range.upperBound - offset)
        guard count > 0, (try? handle.seek(toOffset: UInt64(offset))) != nil else { return nil }
        Task { await FileCache.shared.keepWarm(object) }
        return try? handle.read(upToCount: Int(count))
    }

    func write(_ data: Data, at offset: Int64) {
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil else { return }
        do { try handle.write(contentsOf: data) } catch { return }
        merge(offset..<(offset + Int64(data.count)))
        save()
        Task {
            await FileCache.shared.keepWarm(object)
            await MediaCachePolicy.shared.wrote(Int64(data.count))
        }
        if !promoted, let length = shape?.length,
           held.first?.lowerBound == 0, held.first?.upperBound ?? 0 >= length {
            promoted = true
            try? handle.synchronize()
            Task { await FileCache.shared.promote(object) }
        }
    }

    private func merge(_ arrived: Range<Int64>) {
        var merged: [Range<Int64>] = []
        var pending = arrived
        for range in held {
            // Touching counts as overlapping: two runs that meet exactly are one
            // run, and leaving them apart would make a complete file look short.
            if range.lowerBound > pending.upperBound {
                merged.append(pending)
                pending = range
            } else if range.upperBound < pending.lowerBound {
                merged.append(range)
            } else {
                pending = min(range.lowerBound, pending.lowerBound)..<max(range.upperBound, pending.upperBound)
            }
        }
        merged.append(pending)
        held = merged.sorted { $0.lowerBound < $1.lowerBound }
    }

    private struct Record: Codable {
        struct Span: Codable { let start: Int64; let end: Int64 }
        let held: [Span]
        let length: Int64
        let type: String
        let rangesSupported: Bool
    }

    private func save() {
        guard let shape else { return }
        let record = Record(held: held.map { .init(start: $0.lowerBound, end: $0.upperBound) },
                            length: shape.length, type: shape.type, rangesSupported: shape.rangesSupported)
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? data.write(to: index, options: .atomic)
    }
}
