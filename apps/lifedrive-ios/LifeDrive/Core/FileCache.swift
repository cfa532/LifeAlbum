import Foundation

/// Files kept on disk after they have been read once.
///
/// Everything here is keyed by content id, which is the file's CID. That is the
/// right key and not merely a convenient one: it is derived from the bytes, so a
/// hit is always the same file, a renamed or moved file keeps its cache entry,
/// and an edited one misses rather than serving something stale. Disposable copies
/// expire after 14 idle days and share the app’s 8 GB LRU budget.
///
/// The real name is preserved by storing each file inside a directory named for
/// its CID. QuickLook infers a type from the extension, and a cache that renamed
/// everything to a hash would show every file as generic data -- which is the
/// bug this cache sits on top of.
///
/// It lives in Caches, not Documents: the node holds the drive, so anything here
/// is a copy the system may reclaim under pressure without losing anything.
actor FileCache {
    static let shared = FileCache()

    private var generation = 0

    private let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("lifedrive-files", isDirectory: true)
    }()

    /// Returns the cached copy, downloading it only if it is not already here.
    func localCopy(of object: DriveObject, from remote: URL, nodeID: String, retaining: [DriveObject] = [], progress: (@MainActor @Sendable (Int64, Int64) -> Void)? = nil) async throws -> URL {
        try Task.checkCancellation()
        let scope = HouseholdStore.cacheKey("media")
        let expectedGeneration = generation
        let lease = await pin(object)
        defer { withExtendedLifetime(lease) {} }
        let destination = location(for: object)
        expire(destination)
        if FileManager.default.fileExists(atPath: destination.path) {
            touch(destination)
            return destination
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        if let progress { await progress(0, object.size) }
        let observer = progress.map { FileDownloadObserver(size: object.size, progress: $0) }
        let (downloaded, response) = try await NodeConnection.shared.request(node: nodeID, readOnly: true) {
            try await HouseholdStore.transport(for: remote).download(for: URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData), delegate: observer)
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        try Task.checkCancellation()
        guard scope == HouseholdStore.cacheKey("media"), expectedGeneration == generation else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw HouseholdError(L("File access was refused.")) }
        let attributes = try FileManager.default.attributesOfItem(atPath: downloaded.path)
        guard (attributes[.size] as? NSNumber)?.int64Value == object.size else { throw HouseholdError(L("The download was incomplete.")) }
        if let progress { await progress(object.size, object.size) }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: downloaded, to: destination)
        touch(destination)
        prune(bytes: object.size)
        return destination
    }

    /// Downloads for Photos and Files have a separate lifetime from this cache:
    /// pruning must not delete a large video while the system is saving it.
    func downloadCopy(of object: DriveObject, client: DriveClient) async throws -> DownloadedFile {
        try Task.checkCancellation()
        let copy = try DownloadedFile(name: object.displayName)
        let expectedScope = HouseholdStore.cacheKey("media")
        let expectedGeneration = generation
        let cached = location(for: object)
        expire(cached)
        let lease = await MediaCachePolicy.shared.lease(cached.deletingLastPathComponent())
        defer { withExtendedLifetime(lease) {} }
        if FileManager.default.fileExists(atPath: cached.path) {
            // No suspension between finding the cache entry and copying it;
            // another cache operation cannot prune it in the middle.
            try FileManager.default.copyItem(at: cached, to: copy.file)
            touch(cached)
        } else {
            guard let remote = await client.fileURL(for: object.readPath, contentID: object.contentID) else {
                throw HouseholdError(L("LifeDrive could not find this file on your node."))
            }
            try Task.checkCancellation()
            let (downloaded, response) = try await NodeConnection.shared.request(node: client.reachabilityNodeID, readOnly: true) {
                try await HouseholdStore.transport(for: remote).download(for: URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData))
            }
            defer { try? FileManager.default.removeItem(at: downloaded) }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw HouseholdError(L("The node refused this download. Try again after reconnecting."))
            }
            try FileManager.default.moveItem(at: downloaded, to: copy.file)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: copy.file.path)
        guard (attributes[.size] as? NSNumber)?.int64Value == object.size else {
            throw HouseholdError(L("The download was incomplete. Please try again."))
        }
        try Task.checkCancellation()
        if expectedGeneration == generation { adopt(copy.file, as: object, expectedScope: expectedScope) }
        return copy
    }

    /// Keeps the copy that was just uploaded, under the id the node gave it.
    ///
    /// The phone had the bytes; without this it fetched them straight back to
    /// draw the cover, and again to preview the file -- two downloads of
    /// something it had itself sent moments earlier.
    func adopt(_ file: URL, as object: DriveObject, expectedScope: String? = nil) {
        if let expectedScope, expectedScope != HouseholdStore.cacheKey("media") { return }
        let destination = location(for: object)
        expire(destination)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            touch(destination)
            return
        }
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: file, to: destination)
        touch(destination)
        prune(bytes: object.size)
    }

    /// The finished file, if this object has already been fetched whole.
    ///
    /// A video that streamed to completion lands here too, so the next play is
    /// a local file and never consults the network -- see VideoStream.
    func completedCopy(of object: DriveObject) -> URL? {
        let destination = location(for: object)
        expire(destination)
        guard FileManager.default.fileExists(atPath: destination.path) else { return nil }
        touch(destination)
        return destination
    }

    /// Where a video being streamed accumulates, and where its record of which
    /// byte ranges have arrived lives.
    ///
    /// Deliberately not the finished name: a half-written file sitting where a
    /// whole one belongs would be served as complete by `completedCopy`. It
    /// takes that name only once every byte is in it.
    func partialSlot(for object: DriveObject) throws -> (data: URL, index: URL) {
        let destination = location(for: object)
        expire(destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        return (destination.appendingPathExtension("partial"),
                destination.appendingPathExtension("ranges"))
    }

    /// Turns a fully downloaded partial into the finished file.
    func promote(_ object: DriveObject) {
        guard let slot = try? partialSlot(for: object),
              // Nothing to promote means this already happened. Clearing the
              // destination first and discovering that afterwards would delete
              // the finished file this call was meant to produce.
              FileManager.default.fileExists(atPath: slot.data.path) else { return }
        let destination = location(for: object)
        expire(destination)
        try? FileManager.default.removeItem(at: destination)
        guard (try? FileManager.default.moveItem(at: slot.data, to: destination)) != nil else { return }
        try? FileManager.default.removeItem(at: slot.index)
        touch(destination)
        prune(bytes: object.size)
    }

    /// Keeps a directory being written to at the young end of the LRU order, so
    /// prune cannot reclaim a video that is still streaming into it.
    func keepWarm(_ object: DriveObject) {
        touch(location(for: object))
    }

    func pin(_ object: DriveObject) async -> MediaCacheLease {
        await MediaCachePolicy.shared.lease(location(for: object).deletingLastPathComponent())
    }

    private func expire(_ file: URL) {
        let entry = file.deletingLastPathComponent()
        if CacheRetention.expired(entry) { try? FileManager.default.removeItem(at: entry) }
    }

    private func location(for object: DriveObject) -> URL {
        // A file with no content id has nothing stable to key on, so it gets a
        // per-path slot rather than being shared with anything else.
        let key = object.storageKey
        return root.appendingPathComponent(HouseholdStore.cacheKey(key), isDirectory: true)
            .appendingPathComponent(object.displayName)
    }

    /// Access time is the modification date of the entry's directory, which is
    /// what prune orders by. Reading a file does not update it on its own.
    private func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()],
                                               ofItemAtPath: url.deletingLastPathComponent().path)
    }

    private func prune(bytes: Int64 = 0) {
        Task { await MediaCachePolicy.shared.wrote(bytes) }
    }

    private func directorySize(_ url: URL) -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        return files.reduce(0) { sum, file in
            sum + Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
    }

    /// For the settings screen, and for a person who wants the space back.
    func clear() throws {
        generation += 1
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    func size() -> Int64 {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return 0 }
        return entries.reduce(0) { $0 + directorySize($1) }
    }
}

/// Observe the existing download task without replacing its session or TLS policy.
private final class FileDownloadObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let size: Int64
    private let progress: @MainActor @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var lastUpdate: TimeInterval = 0
    init(size: Int64, progress: @escaping @MainActor @Sendable (Int64, Int64) -> Void) {
        self.size = size; self.progress = progress
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = size > 0 ? size : totalBytesExpectedToWrite
        let now = Date.timeIntervalSinceReferenceDate
        lock.lock()
        if now - lastUpdate < 0.08 && (total <= 0 || totalBytesWritten < total) { lock.unlock(); return }
        lastUpdate = now; lock.unlock()
        Task { @MainActor [progress] in progress(totalBytesWritten, total) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
