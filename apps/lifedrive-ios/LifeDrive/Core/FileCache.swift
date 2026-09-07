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

    private let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("lifedrive-files", isDirectory: true)
    }()

    /// Returns the cached copy, downloading it only if it is not already here.
    func localCopy(of object: DriveObject, from remote: URL) async throws -> URL {
        let destination = location(for: object)
        if FileManager.default.fileExists(atPath: destination.path) {
            touch(destination)
            return destination
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let (downloaded, _) = try await URLSession.shared.download(from: remote)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: downloaded, to: destination)
        prune()
        return destination
    }

    private func location(for object: DriveObject) -> URL {
        // A file with no content id has nothing stable to key on, so it gets a
        // per-path slot rather than being shared with anything else.
        let key = object.contentID.isEmpty
            ? String(object.path.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
            : object.contentID
        return root.appendingPathComponent(key, isDirectory: true)
            .appendingPathComponent(object.displayName)
    }

    /// Access time is the modification date of the entry's directory, which is
    /// what prune orders by. Reading a file does not update it on its own.
    private func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()],
                                               ofItemAtPath: url.deletingLastPathComponent().path)
    }

    private func prune() {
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
    func clear() {
        try? FileManager.default.removeItem(at: root)
    }

    func size() -> Int64 {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return 0 }
        return entries.reduce(0) { $0 + directorySize($1) }
    }
}
