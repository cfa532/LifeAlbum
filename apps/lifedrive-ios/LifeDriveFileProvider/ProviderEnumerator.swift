import CryptoKit
import FileProvider
import Foundation

final class ProviderEnumerator: NSObject, NSFileProviderEnumerator {
    private let state: EnumerationState
    private let operations = ProviderOperations()

    init(container: NSFileProviderItemIdentifier, backend: ProviderBackend, domain: NSFileProviderDomainIdentifier) {
        state = EnumerationState(container: container, backend: backend, domain: domain)
    }
    func invalidate() { operations.invalidate() }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        _ = operations.run { [state] _ in
            do {
                let (items, next) = try await state.page(page)
                observer.didEnumerate(items.map(ProviderItem.init))
                observer.finishEnumerating(upTo: next)
            } catch { observer.finishEnumeratingWithError(providerError(error)) }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        _ = operations.run { [state] _ in
            do {
                let (updated, deleted, next) = try await state.changes(from: anchor)
                for start in stride(from: 0, to: updated.count, by: 100) {
                    observer.didUpdate(updated[start..<min(start + 100, updated.count)].map(ProviderItem.init))
                }
                for start in stride(from: 0, to: deleted.count, by: 100) {
                    observer.didDeleteItems(withIdentifiers: Array(deleted[start..<min(start + 100, deleted.count)]))
                }
                observer.finishEnumeratingChanges(upTo: next, moreComing: false)
            } catch { observer.finishEnumeratingWithError(providerError(error)) }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        _ = operations.run { [state] _ in
            completionHandler(try? await state.anchor())
        }
    }
}

private actor EnumerationState {
    private struct Snapshot: Codable {
        let token: Data
        let objects: [DriveObject]
    }
    private let container: NSFileProviderItemIdentifier
    private let backend: ProviderBackend
    private let domain: NSFileProviderDomainIdentifier
    private var current: Snapshot?
    private var pages: Snapshot?
    private var initialAnchorSnapshot: Snapshot?

    init(container: NSFileProviderItemIdentifier, backend: ProviderBackend, domain: NSFileProviderDomainIdentifier) {
        self.container = container; self.backend = backend; self.domain = domain
    }

    private func snapshotURL() throws -> URL {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FilesAccess.appGroup) else {
            throw NSFileProviderError(.notAuthenticated)
        }
        let directory = group.appendingPathComponent("FilesMetadata/" + domain.rawValue, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = SHA256.hash(data: Data(container.rawValue.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".json")
    }

    private func capture() async throws -> Snapshot {
        let all = try await backend.listing()
        let selected: [DriveObject]
        if container == .workingSet { selected = all }
        else {
            let path = try ProviderItem.path(container)
            if path != "/", !all.contains(where: { $0.path == path && $0.isFolder }) {
                throw NSFileProviderError(.noSuchItem)
            }
            selected = all.filter { $0.parentPath == path }
        }
        let objects = selected.sorted { $0.path < $1.path }
        // Name the content, not the capture: iOS creates a fresh enumerator per
        // request, and a random token there reads as a change on every anchor
        // query, expires the stored anchor and re-enumerates without end.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = SHA256.hash(data: try encoder.encode(objects)).map { String(format: "%02x", $0) }.joined()
        return Snapshot(token: Data(digest.utf8), objects: objects)
    }

    private func save(_ snapshot: Snapshot) throws {
        _ = try FilesAccess.load(domain)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: snapshotURL(), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        current = snapshot
    }

    func anchor() async throws -> NSFileProviderSyncAnchor {
        if current == nil {
            try save(try await capture())
            initialAnchorSnapshot = current
        }
        return NSFileProviderSyncAnchor(current!.token)
    }

    func page(_ page: NSFileProviderPage) async throws -> ([DriveObject], NSFileProviderPage?) {
        _ = try FilesAccess.load(domain)
        let offset: Int
        if page.rawValue == NSFileProviderPage.initialPageSortedByName as Data || page.rawValue == NSFileProviderPage.initialPageSortedByDate as Data {
            // Pair the first page with an anchor requested just before it.
            // Consume that snapshot once: a later refresh uses the shared
            // catalog, which limits how often the node is contacted.
            if let initialAnchorSnapshot {
                pages = initialAnchorSnapshot
                self.initialAnchorSnapshot = nil
            } else {
                let fresh = try await capture()
                try save(fresh)
                pages = fresh
            }
            offset = 0
        } else {
            guard let raw = String(data: page.rawValue, encoding: .utf8) else { throw NSFileProviderError(.syncAnchorExpired) }
            let parts = raw.split(separator: ":")
            guard parts.count == 2, let index = Int(parts[1]), index >= 0,
                  let pages, parts[0] == String(decoding: pages.token, as: UTF8.self) else {
                throw NSFileProviderError(.syncAnchorExpired)
            }
            offset = index
        }
        guard let pages, offset <= pages.objects.count else { throw NSFileProviderError(.syncAnchorExpired) }
        let end = min(offset + 100, pages.objects.count)
        let next = end < pages.objects.count
            ? NSFileProviderPage(Data("\(String(decoding: pages.token, as: UTF8.self)):\(end)".utf8)) : nil
        return (Array(pages.objects[offset..<end]), next)
    }

    func changes(from anchor: NSFileProviderSyncAnchor) async throws -> ([DriveObject], [NSFileProviderItemIdentifier], NSFileProviderSyncAnchor) {
        _ = try FilesAccess.load(domain)
        let previous = current ?? (try? JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: snapshotURL())))
        guard let previous, previous.token == anchor.rawValue else { throw NSFileProviderError(.syncAnchorExpired) }
        let next = try await capture()
        initialAnchorSnapshot = nil
        let old = Dictionary(previous.objects.map { ($0.path, $0) }, uniquingKeysWith: { _, last in last })
        let paths = Set(next.objects.map(\.path))
        let updated = next.objects.filter { old[$0.path] != $0 }
        let deleted = previous.objects.filter { !paths.contains($0.path) }.map { ProviderItem.identifier($0.path) }
        // Repeated system polls must not churn anchors or rewrite snapshots
        // when the cached (or freshly fetched) catalog has not changed.
        if updated.isEmpty && deleted.isEmpty {
            current = previous
            return ([], [], NSFileProviderSyncAnchor(previous.token))
        }
        try save(next)
        return (updated, deleted, NSFileProviderSyncAnchor(next.token))
    }
}
