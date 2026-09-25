import FileProvider
import Foundation

/// Files/Finder can request items and enumerate several containers in a burst.
/// Share one catalog per domain, and retain the cooldown across extension exits.
private actor ProviderCatalog {
    static let shared = ProviderCatalog()
    private static let refreshInterval: TimeInterval = 5 * 60
    private static let maximumBackoff: TimeInterval = 30 * 60

    private struct Cache: Codable {
        var revision = Data()
        var objects: [DriveObject]?
        var refreshedAt = Date.distantPast
        var retryAfter = Date.distantPast
        var failures = 0
        var authenticationFailed = false
    }

    private var caches: [NSFileProviderDomainIdentifier: Cache] = [:]
    private var pending: [NSFileProviderDomainIdentifier: Task<[DriveObject], Error>] = [:]

    func listing(domain: NSFileProviderDomainIdentifier, fresh: Bool) async throws -> [DriveObject] {
        try Task.checkCancellation()
        let credential = try FilesAccess.load(domain)
        let revision = try FilesAccess.catalogRevision(domain)
        let url = try FilesAccess.metadataDirectory(domain).appendingPathComponent("catalog-cache.json")
        var cached = caches[domain] ?? (try? JSONDecoder().decode(Cache.self, from: Data(contentsOf: url))) ?? Cache()
        if cached.revision != revision {
            cached.objects = nil
            // Credential renewal may fix an authentication refusal immediately.
            // Other failures keep their cooldown even if the app signals again.
            if cached.authenticationFailed { cached.retryAfter = .distantPast; cached.failures = 0 }
        }
        caches[domain] = cached
        let age = Date().timeIntervalSince(cached.refreshedAt)
        if !fresh, cached.revision == revision, age >= 0, age < Self.refreshInterval,
           let objects = cached.objects { return objects }
        if Date() < cached.retryAfter {
            throw NSFileProviderError(cached.authenticationFailed ? .notAuthenticated : .serverUnreachable)
        }

        let task: Task<[DriveObject], Error>
        if let existing = pending[domain] {
            task = existing
        } else {
            task = Task {
                defer { self.pending[domain] = nil }
                var next = cached
                do {
                    let objects = try await DriveClient(identity: credential.identity).list(requireComplete: true)
                    guard try FilesAccess.load(domain) == credential,
                          try FilesAccess.catalogRevision(domain) == revision else { throw CancellationError() }
                    next = Cache(revision: revision, objects: objects, refreshedAt: Date())
                    self.store(next, domain: domain, url: url)
                    return objects
                } catch {
                    // Cancellation or a local invalidation isn't a node failure.
                    if !(error is CancellationError) {
                        next.objects = nil
                        next.revision = revision
                        next.failures = min(next.failures + 1, 4)
                        next.authenticationFailed = (providerError(error) as NSError).code == NSFileProviderError.notAuthenticated.rawValue
                        let delay = min(Self.maximumBackoff, Self.refreshInterval * pow(2, Double(next.failures - 1)))
                        next.retryAfter = Date().addingTimeInterval(delay)
                        self.store(next, domain: domain, url: url)
                    }
                    throw error
                }
            }
            pending[domain] = task
        }
        // One cancelled enumerator must not cancel a catalog shared by others.
        let objects = try await task.value
        try Task.checkCancellation()
        guard try FilesAccess.load(domain) == credential,
              try FilesAccess.catalogRevision(domain) == revision else { throw CancellationError() }
        return objects
    }

    private func store(_ cache: Cache, domain: NSFileProviderDomainIdentifier, url: URL) {
        caches[domain] = cache
        // A full disk must not turn a successful listing into a retry storm.
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

actor ProviderBackend {
    let domain: NSFileProviderDomain
    private var writeTail: Task<ProviderItem, Error>?

    init(domain: NSFileProviderDomain) { self.domain = domain }

    func client() throws -> DriveClient {
        try Task.checkCancellation()
        return DriveClient(identity: try FilesAccess.load(domain.identifier).identity)
    }

    func listing(fresh: Bool = false) async throws -> [DriveObject] {
        try await ProviderCatalog.shared.listing(domain: domain.identifier, fresh: fresh)
    }

    func item(_ identifier: NSFileProviderItemIdentifier, fresh: Bool = false) async throws -> ProviderItem {
        _ = try FilesAccess.load(domain.identifier)
        if identifier == .rootContainer { return ProviderItem() }
        let path = try ProviderItem.path(identifier)
        guard let object = try await listing(fresh: fresh).first(where: { $0.path == path }) else {
            throw NSFileProviderError(.noSuchItem)
        }
        return ProviderItem(object)
    }

    func download(_ identifier: NSFileProviderItemIdentifier, version: NSFileProviderItemVersion?,
                  progress: Progress) async throws -> (URL, ProviderItem) {
        let item = try await item(identifier, fresh: true)
        guard let object = item.object, !object.isFolder else { throw NSFileProviderError(.noSuchItem) }
        if let version, version.contentVersion != item.itemVersion.contentVersion {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: L("The file changed on the node. Try downloading it again.")])
        }
        guard let manager = NSFileProviderManager(for: domain) else { throw NSFileProviderError(.providerNotFound) }
        let directory = try manager.temporaryDirectoryURL()
        let url = directory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        var delivered = false
        defer { if !delivered { try? FileManager.default.removeItem(at: url) } }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        let drive = try client()
        progress.totalUnitCount = max(1, object.size)
        var offset: Int64 = 0
        while offset < object.size {
            try Task.checkCancellation()
            _ = try FilesAccess.load(domain.identifier)
            let count = min(1 << 20, object.size - offset)
            let bytes = try await drive.readRange(object.path, offset: offset, count: count, contentID: object.contentID)
            try Task.checkCancellation()
            guard bytes.count == Int(count) else { throw NSFileProviderError(.serverUnreachable) }
            try output.write(contentsOf: bytes)
            offset += count
            progress.completedUnitCount = offset
        }
        // A remote replacement during a multi-span read must not yield a mixed
        // version. The provider itself never replaces existing files.
        let confirmed = try await self.item(identifier, fresh: true)
        guard confirmed.itemVersion == item.itemVersion else { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: L("The file changed on the node. Try downloading it again.")]) }
        try output.synchronize()
        progress.completedUnitCount = progress.totalUnitCount
        delivered = true
        return (url, item)
    }

    func create(name: String, parent: NSFileProviderItemIdentifier, folder: Bool, contents: URL?,
                mayAlreadyExist: Bool, progress: Progress) async throws -> ProviderItem {
        let previous = writeTail
        let domainID = domain.identifier
        let task = Task<ProviderItem, Error> {
            _ = try? await previous?.value
            try Task.checkCancellation()
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let listing = try await self.listing(fresh: true)
            let parentItem = try await self.item(parent)
            guard parentItem.object == nil || parentItem.object?.isFolder == true else {
                throw NSFileProviderError(.noSuchItem)
            }
            let parentPath = try ProviderItem.path(parent)
            let path = (parentPath == "/" ? "" : parentPath) + "/" + name
            if let existing = listing.first(where: { $0.path == path }) {
                // A repeated folder creation can be merged only when the system
                // explicitly indicates it may be replaying an earlier success.
                if folder && existing.isFolder && mayAlreadyExist { return ProviderItem(existing) }
                // An upload may have committed before its completion reply was
                // lost. Confirm every byte before acknowledging a replay; size
                // alone must never turn a collision into success.
                if !folder, !existing.isFolder, let contents,
                   try await self.matches(contents, object: existing, progress: progress) {
                    return ProviderItem(existing)
                }
                throw NSError(domain: NSFileProviderErrorDomain, code: NSFileProviderError.filenameCollision.rawValue,
                              userInfo: [NSFileProviderErrorItemKey: ProviderItem(existing)])
            }
            let drive = try self.client()
            // Invalidate even if a committed write loses its completion reply.
            defer { try? FilesAccess.invalidateCatalog(domainID) }
            if folder {
                guard let saved = try await drive.createFolder(named: name, in: parentPath) else {
                    throw NSFileProviderError(.serverUnreachable)
                }
                return ProviderItem(saved)
            }
            // Upload uses the URL's leaf name. Stage in an isolated directory;
            // copyItem streams/clones on disk and never buffers the whole blob.
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let staged = directory.appendingPathComponent(name)
            if let contents {
                let values = try contents.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                try FileManager.default.copyItem(at: contents, to: staged)
            } else {
                try Data().write(to: staged)
            }
            guard let saved = try await drive.upload(staged, into: parentPath, kind: driveKind(for: name), validateAccess: {
                _ = try FilesAccess.load(domainID)
            }, progress: { fraction in
                progress.completedUnitCount = Int64(fraction * 1000)
            }) else { throw NSFileProviderError(.serverUnreachable) }
            return ProviderItem(saved)
        }
        writeTail = task
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    func modify(_ identifier: NSFileProviderItemIdentifier, version: NSFileProviderItemVersion,
                contents: URL, progress: Progress) async throws -> ProviderItem {
        let previous = writeTail
        let domainID = domain.identifier
        let task = Task<ProviderItem, Error> {
            _ = try? await previous?.value
            try Task.checkCancellation()
            let current = try await self.item(identifier, fresh: true)
            guard let object = current.object, !object.isFolder, !object.contentID.isEmpty else {
                throw CocoaError(.fileWriteNoPermission)
            }
            // Recover a completion reply lost after the node committed.
            if current.itemVersion.contentVersion != version.contentVersion {
                if try await self.matches(contents, object: object, progress: progress) { return current }
                throw NSFileProviderError(.cannotSynchronize, userInfo: [NSLocalizedDescriptionKey: L("This file changed on the node. Keep your local copy and resolve the conflict before saving.")])
            }
            let values = try contents.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let staged = directory.appendingPathComponent(object.displayName)
            try FileManager.default.copyItem(at: contents, to: staged)
            let drive = try self.client()
            defer { try? FilesAccess.invalidateCatalog(domainID) }
            guard let saved = try await drive.upload(staged, into: object.parentPath, kind: object.kind,
                replacingContentID: object.contentID, validateAccess: { _ = try FilesAccess.load(domainID) },
                progress: { progress.completedUnitCount = Int64($0 * 1000) }) else {
                throw NSFileProviderError(.serverUnreachable)
            }
            return ProviderItem(saved)
        }
        writeTail = task
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private func matches(_ url: URL, object: DriveObject, progress: Progress) async throws -> Bool {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              Int64(values.fileSize ?? -1) == object.size else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let drive = try client()
        var offset: Int64 = 0
        while offset < object.size {
            try Task.checkCancellation()
            _ = try FilesAccess.load(domain.identifier)
            let count = min(1 << 20, object.size - offset)
            let local = try handle.read(upToCount: Int(count)) ?? Data()
            let remote = try await drive.readRange(object.path, offset: offset, count: count, contentID: object.contentID)
            guard local.count == Int(count), remote == local else { return false }
            offset += count
            progress.completedUnitCount = Int64(Double(offset) / Double(max(1, object.size)) * 1000)
        }
        let confirmed = try await item(ProviderItem.identifier(object.path), fresh: true)
        return confirmed.object == object
    }
}
