import Foundation

/// Modification dates on cache entries are explicit last-access timestamps.
enum CacheRetention {
    static let lifetime: TimeInterval = 14 * 24 * 60 * 60
    static func accessed(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
    static func expired(_ url: URL, now: Date = Date()) -> Bool { now.timeIntervalSince(accessed(url)) > lifetime }
    static func touch(_ url: URL) { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path) }
}

/// A live transfer/player owns its lease. Releasing it makes the bytes eligible
/// for normal expiry and LRU cleanup, without changing their last-access date.
final class MediaCacheLease: Sendable {
    private let id: UUID
    init(id: UUID) { self.id = id }
    deinit { let id = id; Task { await MediaCachePolicy.shared.release(id) } }
}

actor MediaCachePolicy {
    static let shared = MediaCachePolicy()
    private let limit: Int64 = 8_000_000_000
    private let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    private var leases: [UUID: URL] = [:]
    private var lastSweep = Date.distantPast
    private var written: Int64 = 0
    private var knownSize: Int64 = 0

    func lease(_ entry: URL) -> MediaCacheLease {
        let id = UUID()
        leases[id] = entry.standardizedFileURL
        return MediaCacheLease(id: id)
    }
    func release(_ id: UUID) {
        leases[id] = nil
        if knownSize > limit { sweep() }
    }
    func wrote(_ bytes: Int64 = 0) {
        written += max(0, bytes)
        if knownSize + written > limit || written >= 32 * 1024 * 1024 || Date().timeIntervalSince(lastSweep) > 60 { sweep() }
    }

    /// One shared budget across disposable content and listing caches. Never
    /// visits uploads, exports, Documents, Photos or the original shared drive.
    func sweep() {
        let now = Date()
        lastSweep = now; written = 0
        var entries: [(url: URL, accessed: Date, bytes: Int64)] = []
        for name in ["lifedrive-files", "lifedrive-downloaded-content-v1", "lifedrive-covers", "lifedrive-peeks", "lifedrive-chat-pages-v1"] {
            let root = base.appendingPathComponent(name, isDirectory: true)
            for entry in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                entries.append((entry, CacheRetention.accessed(entry), allocatedSize(entry)))
            }
        }
        let listings = base.appendingPathComponent("lifedrive-network-listings-v1", isDirectory: true)
        if let files = FileManager.default.enumerator(at: listings, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in files {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                entries.append((file, CacheRetention.accessed(file), allocatedSize(file)))
            }
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.bytes }
        let pinned = Set(leases.values)
        for entry in entries.sorted(by: { $0.accessed < $1.accessed }) {
            guard CacheRetention.expired(entry.url, now: now) || total > limit else { continue }
            guard !pinned.contains(entry.url.standardizedFileURL) else { continue }
            // A decoder/export may have just received a cache URL; give it time
            // to open the file. Live streams additionally hold explicit leases.
            let current = CacheRetention.accessed(entry.url)
            guard current == entry.accessed, now.timeIntervalSince(current) > 60 else { continue }
            do { try FileManager.default.removeItem(at: entry.url); total -= entry.bytes } catch {}
        }
        knownSize = total
    }
    private func allocatedSize(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isDirectory != true { return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0) }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            if let value = try? file.resourceValues(forKeys: keys), value.isDirectory != true {
                total += Int64(value.totalFileAllocatedSize ?? value.fileAllocatedSize ?? 0)
            }
        }
        return total
    }
}
