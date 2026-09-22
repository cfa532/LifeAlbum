import Foundation

/// Files kept on disk after they have been read once.
///
/// Everything here is keyed by content id, which is the file's CID. That is the
/// right key and not merely a convenient one: it is derived from the bytes, so a
/// hit is always the same file, a renamed or moved file keeps its cache entry,
/// and an edited one misses rather than serving something stale. No expiry logic
/// is needed because an entry cannot go out of date.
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

    /// Enough for a browsing session on a phone. Least recently used goes first.
    private let budget: Int64 = 512 * 1024 * 1024
    private var generation = 0

    private let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("lifedrive-files", isDirectory: true)
    }()

    /// Returns the cached copy, downloading it only if it is not already here.
    func localCopy(of object: DriveObject, from remote: URL, nodeID: String, retaining: [DriveObject] = []) async throws -> URL {
        try Task.checkCancellation()
        let scope = HouseholdStore.cacheKey("media")
        let expectedGeneration = generation
        let destination = location(for: object)
        if FileManager.default.fileExists(atPath: destination.path) {
            touch(destination)
            return destination
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let (downloaded, response) = try await NodeConnection.shared.request(node: nodeID, readOnly: true) {
            try await HouseholdStore.transport(for: remote).download(for: URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData))
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        try Task.checkCancellation()
        guard scope == HouseholdStore.cacheKey("media"), expectedGeneration == generation else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw HouseholdError(L("File access was refused.")) }
        let attributes = try FileManager.default.attributesOfItem(atPath: downloaded.path)
        guard (attributes[.size] as? NSNumber)?.int64Value == object.size else { throw HouseholdError(L("The download was incomplete.")) }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: downloaded, to: destination)
        // Speculative downloads must not evict the current video or each other.
        let retained = Set(([object] + retaining).map { location(for: $0).deletingLastPathComponent() })
        prune(retaining: retained)
        return destination
    }

    /// Downloads for Photos and Files have a separate lifetime from this cache:
    /// pruning must not delete a large video while the system is saving it.
    func downloadCopy(of object: DriveObject, client: DriveClient) async throws -> DownloadedFile {
        try Task.checkCancellation()
        let copy = try DownloadedFile(name: object.displayName)
        let cached = location(for: object)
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
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            touch(destination)
            return
        }
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: file, to: destination)
        prune()
    }

    /// The finished file, if this object has already been fetched whole.
    ///
    /// A video that streamed to completion lands here too, so the next play is
    /// a local file and never consults the network -- see VideoStream.
    func completedCopy(of object: DriveObject) -> URL? {
        let destination = location(for: object)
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
        try? FileManager.default.removeItem(at: destination)
        guard (try? FileManager.default.moveItem(at: slot.data, to: destination)) != nil else { return }
        try? FileManager.default.removeItem(at: slot.index)
        prune()
    }

    /// Keeps a directory being written to at the young end of the LRU order, so
    /// prune cannot reclaim a video that is still streaming into it.
    func keepWarm(_ object: DriveObject) {
        touch(location(for: object))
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

    private func prune(retaining: Set<URL> = []) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .totalFileAllocatedSizeKey],
            options: .skipsHiddenFiles) else { return }

        var sized: [(url: URL, date: Date, bytes: Int64)] = []
        var total: Int64 = 0
        for entry in entries {
            let bytes = directorySize(entry)
            let date = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            sized.append((entry, date, bytes))
            total += bytes
        }
        guard total > budget else { return }
        for entry in sized.sorted(by: { $0.date < $1.date }) {
            guard total > budget else { break }
            if retaining.contains(entry.url) { continue }
            try? manager.removeItem(at: entry.url)
            total -= entry.bytes
        }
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
