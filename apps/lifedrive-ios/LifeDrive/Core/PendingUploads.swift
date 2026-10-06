import CryptoKit
import Foundation

/// A file picked for Files that the node has not confirmed yet.
///
/// Uploading used to be one pass that ended with the app: iOS suspends a
/// backgrounded app, the transfer fails, and the node's half-written staging
/// object was abandoned. Each file is now a saved job with its own copy of the
/// bytes and the checkpoint the upload last confirmed, so the same transfer
/// continues when the app is back in the foreground.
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
        return (try? JSONDecoder().decode([PendingUpload].self, from: data)) ?? []
    }

    static func save(_ uploads: [PendingUpload], scope: String) {
        let url = index(scope: scope)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(uploads) { try? data.write(to: url, options: .atomic) }
    }

    /// Copies a picked file into the job's own folder. A photo from the library
    /// is a temporary copy its caller deletes, and a file from Files is only
    /// readable while its security scope is open; on APFS the copy is a clone.
    static func stage(_ source: URL, into parentPath: String, kind: String, scope: String) throws -> PendingUpload {
        let upload = PendingUpload(id: UUID(), parentPath: parentPath, name: source.lastPathComponent, kind: kind, checkpoint: nil, completionRequested: false)
        let destination = stagedFile(upload, scope: scope)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: destination)
        return upload
    }

    static func discard(_ upload: PendingUpload, scope: String) {
        try? FileManager.default.removeItem(at: stagedFile(upload, scope: scope).deletingLastPathComponent())
    }

    static func forget(scope: String) {
        try? FileManager.default.removeItem(at: root(scope: scope))
    }
}
