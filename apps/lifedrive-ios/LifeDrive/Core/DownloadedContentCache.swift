import CryptoKit
import Foundation

/// Sparse bytes and derivatives share one versioned entry. Incomplete files
/// are readable only through recorded ranges, never advertised as full copies.
actor DownloadedContentCache {
    static let shared = DownloadedContentCache()
    struct Key: Codable, Hashable, Sendable {
        let scope: String
        let drive: String
        let path: String
        let version: String
        let size: Int64
        let name: String
        static func file(_ object: DriveObject) -> Key {
            Key(scope: HouseholdStore.cacheKey("media"), drive: "files", path: object.storageKey,
                version: object.contentID, size: object.size, name: object.displayName)
        }
    }
    private struct Span: Codable { let start: Int64; let end: Int64 }
    private struct Record: Codable {
        let key: Key
        var spans: [Span]
    }
    private(set) var generation: UInt64 = 0
    private let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("lifedrive-downloaded-content-v1", isDirectory: true)

    private func directory(_ key: Key) -> URL {
        let data = Data([key.scope, key.drive, key.path, key.version, String(key.size)].joined(separator: "\0").utf8)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(digest, isDirectory: true)
    }
    private func payload(_ key: Key) -> URL {
        directory(key).appendingPathComponent("content").appendingPathExtension((key.name as NSString).pathExtension)
    }
    func lease(_ key: Key) async -> MediaCacheLease { await MediaCachePolicy.shared.lease(directory(key)) }
    func touch(_ key: Key) {
        let folder = directory(key)
        if CacheRetention.expired(folder) { try? FileManager.default.removeItem(at: folder) }
        else { CacheRetention.touch(folder) }
    }
    private func record(_ key: Key) -> Record? {
        let directory = directory(key)
        if CacheRetention.expired(directory) { try? FileManager.default.removeItem(at: directory); return nil }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("ranges.json")),
              let record = try? JSONDecoder().decode(Record.self, from: data), record.key == key,
              record.spans.allSatisfy({ $0.start >= 0 && $0.end > $0.start && $0.end <= key.size }) else { return nil }
        return record
    }
    /// Only fully recorded bytes may be used to derive a local image preview.
    func completedFile(_ key: Key) -> URL? {
        guard key.size > 0, let record = record(key),
              record.spans.contains(where: { $0.start == 0 && $0.end == key.size }),
              let size = try? payload(key).resourceValues(forKeys: [.fileSizeKey]).fileSize,
              Int64(size) == key.size else { return nil }
        touch(key)
        return payload(key)
    }
    func read(_ key: Key, offset: Int64, count: Int) -> Data? {
        guard offset >= 0, count > 0, let record = record(key),
              let span = record.spans.first(where: { $0.start <= offset && offset < $0.end }),
              let file = try? FileHandle(forReadingFrom: payload(key)) else { return nil }
        defer { try? file.close() }
        let length = Int(min(Int64(count), span.end - offset))
        guard (try? file.seek(toOffset: UInt64(offset))) != nil,
              let data = try? file.read(upToCount: length), data.count == length else { return nil }
        touch(key)
        return data
    }
    func write(_ data: Data, key: Key, offset: Int64, generation expected: UInt64) {
        guard generation == expected, offset >= 0, offset <= key.size,
              Int64(data.count) <= key.size - offset, !data.isEmpty || key.size == 0 else { return }
        var record = record(key) ?? Record(key: key, spans: [])
        let folder = directory(key), file = payload(key)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: file.path) {
                guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete]) else { return }
                record.spans = []
            }
            let handle = try FileHandle(forUpdating: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: data)
            try handle.synchronize()
            if !data.isEmpty {
                let spans = (record.spans + [Span(start: offset, end: offset + Int64(data.count))]).sorted { $0.start < $1.start }
                var merged: [Span] = []
                for span in spans {
                    if let last = merged.last, span.start <= last.end {
                        merged[merged.count - 1] = Span(start: last.start, end: max(last.end, span.end))
                    } else { merged.append(span) }
                }
                record.spans = merged
            }
            try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("ranges.json"), options: [.atomic, .completeFileProtection])
            touch(key)
            Task { await MediaCachePolicy.shared.wrote(Int64(data.count)) }
        } catch { /* Cache failures must not interrupt delivery of downloaded bytes. */ }
    }
    func preview(_ key: Key) -> Data? {
        guard record(key) != nil, let data = try? Data(contentsOf: directory(key).appendingPathComponent("preview.jpg")) else { return nil }
        touch(key); return data
    }
    func savePreview(_ data: Data, key: Key, generation expected: UInt64) {
        guard generation == expected else { return }
        let record = record(key) ?? Record(key: key, spans: [])
        let folder = directory(key)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent("preview.jpg"), options: [.atomic, .completeFileProtection])
            try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("ranges.json"), options: [.atomic, .completeFileProtection])
            touch(key)
            Task { await MediaCachePolicy.shared.wrote(Int64(data.count)) }
        } catch {}
    }

    func verifiedFile(_ key: Key, checksum: String) -> URL? {
        guard let record = record(key),
              key.size == 0 || (record.spans.count == 1 && record.spans[0].start == 0 && record.spans[0].end == key.size),
              (try? String(contentsOf: directory(key).appendingPathComponent("verified.sha256"), encoding: .utf8)) == checksum,
              FileManager.default.fileExists(atPath: payload(key).path) else { return nil }
        touch(key)
        return payload(key)
    }

    func markVerified(_ key: Key, checksum: String, generation expected: UInt64) throws -> URL {
        guard generation == expected else { throw CancellationError() }
        try Data(checksum.utf8).write(to: directory(key).appendingPathComponent("verified.sha256"), options: [.atomic, .completeFileProtection])
        guard let url = verifiedFile(key, checksum: checksum) else { throw HouseholdError(L("Incomplete file range.")) }
        return url
    }

    func discard(_ key: Key, generation expected: UInt64) {
        guard generation == expected else { return }
        try? FileManager.default.removeItem(at: directory(key))
    }
    /// Shared by Files image prefixes and video poster range requests.
    func fileRange(_ object: DriveObject, client: DriveClient, offset: Int64, count: Int) async throws -> Data {
        let key = Key.file(object), expected = generation
        let lease = await lease(key)
        defer { withExtendedLifetime(lease) {} }
        if let cached = read(key, offset: offset, count: count) { return cached }
        let data = try await client.readPreviewRange(object.readPath, offset: offset, count: Int64(count), contentID: object.contentID)
        try Task.checkCancellation()
        guard key.scope == HouseholdStore.cacheKey("media"), !data.isEmpty, data.count <= count else { throw CancellationError() }
        write(data, key: key, offset: offset, generation: expected)
        return data
    }

    func forget(scope: String, drive: String? = nil) {
        generation &+= 1
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("ranges.json")),
                  let record = try? JSONDecoder().decode(Record.self, from: data), record.key.scope == scope,
                  drive == nil || record.key.drive == drive else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }
    func clear() throws {
        generation &+= 1
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }
}
