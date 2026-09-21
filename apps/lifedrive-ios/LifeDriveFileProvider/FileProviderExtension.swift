import FileProvider
import Foundation

final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    private let backend: ProviderBackend
    private let domain: NSFileProviderDomain
    private let operations = ProviderOperations()

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        backend = ProviderBackend(domain: domain)
        super.init()
    }

    func invalidate() { operations.invalidate() }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        operations.run { [backend] _ in
            do { completionHandler(try await backend.item(identifier), nil) }
            catch { completionHandler(nil, providerError(error)) }
        }
    }

    func fetchContents(for identifier: NSFileProviderItemIdentifier, version: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        operations.run { [backend] progress in
            do {
                let (url, item) = try await backend.download(identifier, version: version, progress: progress)
                completionHandler(url, item, nil)
            } catch { completionHandler(nil, nil, providerError(error)) }
        }
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields,
                    contents: URL?, options: NSFileProviderCreateItemOptions, request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        operations.run { [backend, domain] progress in
            do {
                let item = try await backend.create(name: itemTemplate.filename, parent: itemTemplate.parentItemIdentifier,
                    folder: itemTemplate.contentType == .folder, contents: contents,
                    mayAlreadyExist: options.contains(.mayAlreadyExist), progress: progress)
                completionHandler(item, [], false, nil)
                if let manager = NSFileProviderManager(for: domain) {
                    try? await manager.signalEnumerator(for: item.parentItemIdentifier)
                    try? await manager.signalEnumerator(for: .workingSet)
                }
            } catch { completionHandler(nil, [], false, providerError(error)) }
        }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields, contents: URL?, options: NSFileProviderModifyItemOptions,
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        operations.run { [backend, domain] progress in
            do {
                let current = try await backend.item(item.itemIdentifier)
                guard current.filename == item.filename, current.parentItemIdentifier == item.parentItemIdentifier else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                let saved: ProviderItem
                if changedFields.contains(.contents) {
                    guard let contents else { throw CocoaError(.fileReadNoSuchFile) }
                    saved = try await backend.modify(item.itemIdentifier, version: version, contents: contents, progress: progress)
                } else { saved = current }
                completionHandler(saved, [], false, nil)
                if let manager = NSFileProviderManager(for: domain) {
                    try? await manager.signalEnumerator(for: saved.parentItemIdentifier)
                    try? await manager.signalEnumerator(for: .workingSet)
                }
            } catch { completionHandler(nil, [], false, providerError(error)) }
        }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions, request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        completionHandler(NSFileProviderError(.deletionRejected))
        return Progress(totalUnitCount: 0)
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier,
                    request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        _ = try FilesAccess.load(domain.identifier)
        if containerItemIdentifier != .workingSet { _ = try ProviderItem.path(containerItemIdentifier) }
        return ProviderEnumerator(container: containerItemIdentifier, backend: backend, domain: domain.identifier)
    }
}

/// Cancellation must reach URLSession and the upload's abort path, including
/// when the system invalidates the whole extension rather than one request.
final class ProviderOperations: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var invalidated = false

    func run(_ body: @escaping @Sendable (Progress) async -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1000)
        let id = UUID()
        lock.lock()
        let task = Task { await body(progress); self.finished(id) }
        tasks[id] = task
        if invalidated { task.cancel() }
        lock.unlock()
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    private func finished(_ id: UUID) {
        lock.lock(); tasks.removeValue(forKey: id); lock.unlock()
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        let pending = Array(tasks.values)
        lock.unlock()
        pending.forEach { $0.cancel() }
    }
}

func providerError(_ error: Error) -> Error {
    if error is CancellationError { return CocoaError(.userCancelled) }
    if (error as NSError).domain == NSFileProviderErrorDomain || (error as NSError).domain == NSCocoaErrorDomain { return error }
    if let failure = error as? LifeDriveError, failure.isAuthenticationFailure { return NSFileProviderError(.notAuthenticated) }
    if error.localizedDescription.contains("version_conflict") {
        return NSFileProviderError(.cannotSynchronize, userInfo: [NSLocalizedDescriptionKey: L("This file changed on the node. Keep your local copy and resolve the conflict before saving.")])
    }
    return NSError(domain: NSFileProviderErrorDomain, code: NSFileProviderError.serverUnreachable.rawValue,
                   userInfo: [NSUnderlyingErrorKey: error, NSLocalizedDescriptionKey: error.localizedDescription])
}
