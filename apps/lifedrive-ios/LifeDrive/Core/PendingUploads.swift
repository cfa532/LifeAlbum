import CryptoKit
import Foundation

/// A file picked for Files that the node has not confirmed yet.
///
/// Uploading used to be one pass that ended with the app: iOS suspends a
/// backgrounded app, the transfer fails, and the node's half-written staging
/// object was abandoned. Each file is now a saved job with its own copy of the
/// bytes and the checkpoint the upload last confirmed, so the same transfer
/// continues under a background execution grant or when the app is reopened.
struct PendingUpload: Codable, Identifiable, Sendable {
    let id: UUID
    let parentPath: String
    let name: String
    let kind: String
    var checkpoint: UploadCheckpoint?
    var checkpointGeneration: UInt64?
    var cancellationRequested: Bool?
    var completionRequested: Bool?
}

enum PendingUploads {
    /// Application Support rather than Caches or tmp: the system may clear
    /// those while a job still needs its bytes.
    private static func root(scope: String) -> URL {
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LifeDrive/PendingUploads", isDirectory: true)
            .appendingPathComponent(digest, isDirectory: true)
    }

    private static func index(scope: String) -> URL {
        root(scope: scope).appendingPathComponent("uploads.json")
    }

    static func stagedFile(_ upload: PendingUpload, scope: String) -> URL {
        root(scope: scope).appendingPathComponent(upload.id.uuidString, isDirectory: true)
            .appendingPathComponent(upload.name)
    }

    static func load(scope: String) -> [PendingUpload] {
        guard let data = try? Data(contentsOf: index(scope: scope)) else { return [] }
        let uploads = (try? JSONDecoder().decode([PendingUpload].self, from: data)) ?? []
        // Upgrade copies staged by versions that inherited a provider's
        // complete protection. These jobs can now continue after screen lock.
        for upload in uploads {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                  ofItemAtPath: stagedFile(upload, scope: scope).path)
        }
        return uploads
    }

    static func save(_ uploads: [PendingUpload], scope: String) {
        let url = index(scope: scope)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(uploads) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func isPaused(scope: String) -> Bool {
        UserDefaults.standard.bool(forKey: "uploads-paused-" + root(scope: scope).lastPathComponent)
    }

    static func setPaused(_ paused: Bool, scope: String) {
        UserDefaults.standard.set(paused, forKey: "uploads-paused-" + root(scope: scope).lastPathComponent)
    }

    /// Copies a picked file into the job's own folder. A photo from the library
    /// is a temporary copy its caller deletes, and a file from Files is only
    /// readable while its security scope is open; on APFS the copy is a clone.
    static func stage(_ source: URL, into parentPath: String, kind: String, scope: String) throws -> PendingUpload {
        let upload = PendingUpload(id: UUID(), parentPath: parentPath, name: source.lastPathComponent, kind: kind, checkpoint: nil, completionRequested: false)
        let destination = stagedFile(upload, scope: scope)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            // Provider copies can retain complete protection, which prevents
            // the worker reading subsequent chunks after the phone locks.
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                 ofItemAtPath: destination.path)
        } catch {
            discard(upload, scope: scope)
            throw error
        }
        return upload
    }

    static func discard(_ upload: PendingUpload, scope: String) {
        try? FileManager.default.removeItem(at: stagedFile(upload, scope: scope).deletingLastPathComponent())
    }

    static func forget(scope: String) {
        UserDefaults.standard.removeObject(forKey: "uploads-paused-" + root(scope: scope).lastPathComponent)
        try? FileManager.default.removeItem(at: root(scope: scope))
    }
}
