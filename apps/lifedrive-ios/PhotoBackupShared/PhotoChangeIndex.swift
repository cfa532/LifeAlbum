import Darwin
import Foundation
import Photos

/// A durable work queue, shared by the app and Photos extension. Advancing the
/// Photos token and enqueuing its changes is one atomic write, before uploads.
/// Receipts remain the authority for whether individual resources were saved.
enum PhotoChangeIndex {
    struct Batch: Sendable {
        let key: String
        let pending: [String: String]
    }

    private struct State: Codable {
        var revision = UUID().uuidString
        var authorization: Int
        var token: Data
        var pending: [String: String]
    }

    static func refresh(scope: String, generation: UInt64) async throws -> Batch {
        let key = photoBackupDigest(scope + ":" + String(generation))
        let task = Task.detached(priority: .utility) { try refresh(key: key) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private static func refresh(key: String) throws -> Batch {
        let library = PHPhotoLibrary.shared()
        for _ in 0..<4 {
            try Task.checkCancellation()
            let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard access == .authorized || access == .limited else {
                throw PhotoBackupFailure.unavailable(L("Photo library access is unavailable."))
            }
            let previous = try withState(key: key, persist: false) { $0 }
            var next: State?
            if let previous, previous.authorization == access.rawValue,
               let token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: previous.token) {
                do {
                    var updated = previous
                    for change in try library.fetchPersistentChanges(since: token) {
                        try Task.checkCancellation()
                        let details = try change.changeDetails(for: .asset)
                        for id in details.insertedLocalIdentifiers.union(details.updatedLocalIdentifiers) {
                            updated.pending[id] = UUID().uuidString
                        }
                        for id in details.deletedLocalIdentifiers { updated.pending[id] = nil }
                        // Use the last consumed change's token. Capturing a new
                        // current token here could skip changes arriving mid-read.
                        updated.token = try NSKeyedArchiver.archivedData(withRootObject: change.changeToken, requiringSecureCoding: true)
                    }
                    next = updated
                } catch let error as NSError where error.domain == PHPhotosErrorDomain &&
                    [PHPhotosError.Code.persistentChangeTokenExpired.rawValue,
                     PHPhotosError.Code.persistentChangeDetailsUnavailable.rawValue].contains(error.code) {
                    // History was pruned: a baseline is necessary to recover.
                }
            }
            if next == nil {
                // Snapshot the token BEFORE inventory. Later changes can be
                // replayed harmlessly, but must never be skipped.
                let token = try NSKeyedArchiver.archivedData(withRootObject: library.currentChangeToken, requiringSecureCoding: true)
                let assets = PHAsset.fetchAssets(with: nil)
                var pending: [String: String] = [:]
                for index in 0..<assets.count {
                    try Task.checkCancellation()
                    let asset = assets.object(at: index)
                    if asset.mediaType == .image || asset.mediaType == .video {
                        pending[asset.localIdentifier] = UUID().uuidString
                    }
                }
                next = State(authorization: access.rawValue, token: token, pending: pending)
            }
            try Task.checkCancellation()
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == access else { continue }
            let saved: State? = try withState(key: key) { current in
                guard current?.revision == previous?.revision else { return nil }
                var updated = next!
                updated.revision = UUID().uuidString
                current = updated
                return updated
            }
            if let saved { return Batch(key: key, pending: saved.pending) }
            // The other process advanced the token or completed work. Re-read
            // rather than replacing its queue with this stale snapshot.
        }
        throw PhotoBackupFailure.unavailable(L("Photo changes are still being saved. Try again shortly."))
    }

    static func acknowledge(_ completed: [String: String], in batch: Batch) throws {
        guard !completed.isEmpty else { return }
        try withState(key: batch.key) { state in
            guard var updated = state else { return }
            for (id, marker) in completed where updated.pending[id] == marker {
                updated.pending[id] = nil
            }
            // A later edit gets a new marker and survives an older upload's
            // completion, including completions from the other process.
            updated.revision = UUID().uuidString
            state = updated
        }
    }

    private static func withState<T>(key: String, persist: Bool = true,
                                     _ body: (inout State?) throws -> T) throws -> T {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.uk.inoku.lifedrive") else {
            throw PhotoBackupFailure.unavailable(L("Photo change index is unavailable."))
        }
        var directory = group.appendingPathComponent("Library/Application Support/PhotoChangeIndex", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let descriptor = open(directory.appendingPathComponent(key + ".lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw PhotoBackupFailure.unavailable(L("Cannot open photo change index.")) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw PhotoBackupFailure.unavailable(L("Cannot lock photo change index.")) }
        defer { flock(descriptor, LOCK_UN) }
        let url = directory.appendingPathComponent(key + ".json")
        var state: State?
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            do { state = try JSONDecoder().decode(State.self, from: data) }
            catch is DecodingError {
                // A damaged index can be rebuilt from Photos and the separate
                // durable receipts. Protected/unreadable files still throw.
                state = nil
            }
        }
        let result = try body(&state)
        if persist, let state {
            try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return result
    }
}
