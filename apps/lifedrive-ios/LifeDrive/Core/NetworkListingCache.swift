import CryptoKit
import Foundation

/// Last successful metadata only, scoped to an account and share. Disk I/O runs
/// on this actor, never on the UI actor; the server still authorizes every read.
actor NetworkListingCache {
    static let shared = NetworkListingCache()
    private(set) var generation: UInt64 = 0
    private let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("lifedrive-network-listings-v1", isDirectory: true)
    private struct Folder: Codable {
        let scope: String
        let drive: String
        let path: String
        let entries: [NetworkEntry]
    }
    private struct Connections: Codable {
        let scope: String
        let drives: [NetworkDrive]
    }
    private var folders: [String: Folder] = [:]
    private var order: [String] = []
    private var connections: [String: [NetworkDrive]] = [:]

    private func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func directory(_ scope: String) -> URL { root.appendingPathComponent(hash(scope), isDirectory: true) }
    private func driveDirectory(_ scope: String, _ drive: String) -> URL { directory(scope).appendingPathComponent(hash(drive), isDirectory: true) }
    private func file(_ scope: String, _ drive: String, _ path: String) -> URL {
        driveDirectory(scope, drive).appendingPathComponent(hash(path) + ".json")
    }
    private func key(_ scope: String, _ drive: String, _ path: String) -> String { [scope, drive, path].joined(separator: "\0") }

    func folder(scope: String, drive: String, path: String) -> [NetworkEntry]? {
        let key = key(scope, drive, path)
        let url = file(scope, drive, path)
        if CacheRetention.expired(url) { folders[key] = nil; try? FileManager.default.removeItem(at: url); return nil }
        CacheRetention.touch(url)
        if let cached = folders[key] { remember(cached); return cached.entries }
        guard let data = try? Data(contentsOf: file(scope, drive, path)), data.count <= 8 * 1024 * 1024,
              let cached = try? JSONDecoder().decode(Folder.self, from: data),
              cached.scope == scope, cached.drive == drive, cached.path == path else { return nil }
        remember(cached)
        return cached.entries
    }
    func saveFolder(_ entries: [NetworkEntry], scope: String, drive: String, path: String, generation expected: UInt64) {
        guard generation == expected else { return }
        let snapshot = Folder(scope: scope, drive: drive, path: path, entries: entries)
        guard let data = try? JSONEncoder().encode(snapshot), data.count <= 8 * 1024 * 1024 else { return }
        remember(snapshot)
        write(data, to: file(scope, drive, path))
    }
    private func remember(_ folder: Folder) {
        let key = key(folder.scope, folder.drive, folder.path)
        folders[key] = folder
        order.removeAll { $0 == key }; order.append(key)
        while order.count > 24 || folders.values.reduce(0, { $0 + $1.entries.count }) > 40_000 {
            folders.removeValue(forKey: order.removeFirst())
        }
    }
    func drives(scope: String) -> [NetworkDrive]? {
        let url = directory(scope).appendingPathComponent("drives.json")
        if CacheRetention.expired(url) { connections[scope] = nil; try? FileManager.default.removeItem(at: url); return nil }
        CacheRetention.touch(url)
        if let cached = connections[scope] { return cached }
        guard let data = try? Data(contentsOf: directory(scope).appendingPathComponent("drives.json")),
              let cached = try? JSONDecoder().decode(Connections.self, from: data), cached.scope == scope else { return nil }
        connections[scope] = cached.drives
        return cached.drives
    }
    func saveDrives(_ drives: [NetworkDrive], scope: String, generation expected: UInt64) async {
        guard generation == expected else { return }
        let removed = Set(self.drives(scope: scope)?.map(\.id) ?? []).subtracting(drives.map(\.id))
        if !removed.isEmpty {
            generation &+= 1
            for drive in removed { purgeDrive(scope: scope, drive: drive) }
        }
        persistDrives(drives, scope: scope)
        for drive in removed { await DownloadedContentCache.shared.forget(scope: scope, drive: drive) }
    }
    func updateDrive(_ original: NetworkDrive, to updated: NetworkDrive?, scope: String) async {
        generation &+= 1
        var drives = self.drives(scope: scope) ?? []
        drives.removeAll { $0.id == original.id }
        if let updated { drives.append(updated) }
        else { purgeDrive(scope: scope, drive: original.id) }
        persistDrives(drives, scope: scope)
        if updated == nil { await DownloadedContentCache.shared.forget(scope: scope, drive: original.id) }
    }
    private func persistDrives(_ drives: [NetworkDrive], scope: String) {
        connections[scope] = drives
        guard let data = try? JSONEncoder().encode(Connections(scope: scope, drives: drives)) else { return }
        write(data, to: directory(scope).appendingPathComponent("drives.json"))
    }
    func forgetFolder(scope: String, drive: String, path: String) {
        generation &+= 1
        let key = key(scope, drive, path)
        folders.removeValue(forKey: key); order.removeAll { $0 == key }
        try? FileManager.default.removeItem(at: file(scope, drive, path))
    }
    func forget(scope: String) async {
        generation &+= 1
        folders = folders.filter { $0.value.scope != scope }
        order.removeAll { folders[$0] == nil }
        connections.removeValue(forKey: scope)
        try? FileManager.default.removeItem(at: directory(scope))
        await DownloadedContentCache.shared.forget(scope: scope)
    }
    private func purgeDrive(scope: String, drive: String) {
        folders = folders.filter { $0.value.scope != scope || $0.value.drive != drive }
        order.removeAll { folders[$0] == nil }
        try? FileManager.default.removeItem(at: driveDirectory(scope, drive))
    }
    private func write(_ data: Data, to file: URL) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            Task { await MediaCachePolicy.shared.wrote(Int64(data.count)) }
        } catch { /* Cache availability never prevents browsing. */ }
    }
}
