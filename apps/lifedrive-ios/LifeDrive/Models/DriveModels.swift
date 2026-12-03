import Foundation
import os
import UniformTypeIdentifiers

/// One object in the drive, as `drive_list` and the mutation entries report it.
/// The path is the identity: LifeDrive addresses objects by path, not by an id
/// the server invents, so a move changes what an object is called and nothing
/// has to be reconciled afterwards.
struct DriveObject: Identifiable, Hashable, Sendable, Codable {
    var storageArea: String?
    var isBackup: Bool { storageArea == "backups" }
    var storageKey: String { (storageArea ?? "files") + ":" + (contentID.isEmpty ? readPath : contentID) }
    var readPath: String { trashPath ?? path }
    let path: String
    let displayName: String
    let kind: String
    let parentPath: String
    let mediaType: String
    let size: Int64
    let contentID: String
    /// When the node last committed this object. Nodes that keep no times, and
    /// objects staged but not yet committed, report none.
    let modifiedAt: Date?
    let createdAt: Date?
    let capturedAt: Date?
    var originalDate: Date? { capturedAt ?? createdAt ?? modifiedAt }
    /// Set only for objects listed from the trash.
    let originalPath: String?
    let trashPath: String?

    var id: String { (storageArea ?? "files") + ":" + (trashPath ?? path) }

    /// Keep the first row for each storage area/read path. Staged-upload
    /// ancestors may repeat catalog folders from an earlier listing page.
    /// Names or CIDs alone are not identities: different devices and copies
    /// of the same content must remain separate.
    static func uniqueListing(_ objects: [DriveObject]) -> [DriveObject] {
        var seen = Set<String>()
        return objects.filter { seen.insert($0.id).inserted }
    }

    var isFolder: Bool { kind == "folder" }
    var previewKind: String {
        if isFolder { return "folder" }
        let ext = (displayName as NSString).pathExtension
        let key = kind + "\u{0}" + mediaType + "\u{0}" + ext
        if let known = Self.previewKinds.withLock({ $0[key] }) { return known }
        // A generic node MIME type must not hide a recognized filename, such as DNG.
        let types = [UTType(mimeType: mediaType), UTType(filenameExtension: ext)].compactMap { $0 }
        let resolved: String
        if mediaType.hasPrefix("image/") || types.contains(where: { $0.conforms(to: .image) }) { resolved = "image" }
        else if mediaType.hasPrefix("video/") || types.contains(where: { $0.conforms(to: .movie) }) { resolved = "video" }
        else {
            let inferred = driveKind(for: displayName)
            resolved = ["image", "video"].contains(inferred) ? inferred : kind
        }
        Self.previewKinds.withLock { $0[key] = resolved }
        return resolved
    }
    /// `UTType(mimeType:)` and `UTType(filenameExtension:)` are synchronous XPC
    /// round trips to Launch Services. Views evaluate `previewKind` for every
    /// file on every render, so the main thread waited on that service again and
    /// again (profiled on cPhone: the UI froze with LePan at 0% CPU). The answer
    /// depends only on kind, MIME type and extension -- the 13.7k-file backup
    /// listing has 21 combinations -- so each is resolved once per launch.
    private static let previewKinds = OSAllocatedUnfairLock(initialState: [String: String]())

    /// Accepted ingress establishes folders before the node commits the tree.
    var backupAncestorFolders: [DriveObject] {
        guard isBackup else { return [] }
        var path = ""
        return parentPath.split(separator: "/").compactMap { part in
            let parent = path.isEmpty ? "/" : path
            path += "/" + part
            guard var folder = DriveObject(.map([
                "path": .string(path), "display_name": .string(String(part)),
                "parent_path": .string(parent), "kind": .string("folder"),
            ])) else { return nil }
            folder.storageArea = storageArea
            return folder
        }
    }

    /// Preserve media identity and metadata when previewing a path change.
    init(relocating object: DriveObject, to path: String, clearTrash: Bool = false) {
        storageArea = object.storageArea
        self.path = path
        displayName = (path as NSString).lastPathComponent
        parentPath = (path as NSString).deletingLastPathComponent
        kind = object.kind
        mediaType = object.mediaType
        size = object.size
        contentID = object.contentID
        modifiedAt = object.modifiedAt
        createdAt = object.createdAt
        capturedAt = object.capturedAt
        originalPath = clearTrash ? nil : object.originalPath
        trashPath = clearTrash ? nil : object.trashPath
    }

    /// Match the node's canonical trash key while its mutation is pending.
    init(trashing object: DriveObject) {
        storageArea = object.storageArea
        path = object.path
        displayName = object.displayName
        parentPath = "/"
        kind = object.kind
        mediaType = object.mediaType
        size = object.size
        contentID = object.contentID
        modifiedAt = object.modifiedAt
        createdAt = object.createdAt
        capturedAt = object.capturedAt
        originalPath = object.path
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        trashPath = "/.lifedrive-trash/" + (object.path.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
    }

    init?(_ value: HproseValue) {
        guard let record = value.mapValue, let path = record["path"]?.stringValue else { return nil }
        self.path = path
        displayName = record["display_name"]?.stringValue ?? (path as NSString).lastPathComponent
        kind = record["kind"]?.stringValue ?? "file"
        // The node spells the drive root "root", not "/", in parent_path -- see
        // parentID in common.go. Paths everywhere else in this client are real
        // paths, so it is normalised here at the boundary rather than left for
        // each caller to remember; forgetting it made the root folder list
        // empty no matter what the drive held.
        let parent = record["parent_path"]?.stringValue ?? "root"
        parentPath = parent == "root" ? "/" : parent
        mediaType = record["media_type"]?.stringValue ?? "application/octet-stream"
        size = record["plaintext_size"]?.intValue ?? 0
        contentID = record["content_id"]?.stringValue ?? ""
        modifiedAt = record["modified_at"]?.stringValue.flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        createdAt = record["created_at"]?.stringValue.flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        capturedAt = ["taken_at", "captured_at", "original_date"].compactMap { key in
            record[key]?.stringValue.flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        }.first
        originalPath = record["original_path"]?.stringValue
        trashPath = record["trash_path"]?.stringValue
    }
}

/// A published link or an upload link. The node keeps both in one registry and
/// tells them apart by `kind`, so this does too.
struct ShareRecord: Identifiable, Hashable, Sendable {
    let token: String
    let path: String
    let kind: String
    let createdAt: String
    let expiresAt: String
    let maxViewers: Int
    let viewersUsed: Int
    let exhausted: Bool
    let passwordProtected: Bool
    let maxBytes: Int64
    /// An upload link that keeps files as they arrive instead of holding them for approval.
    let autoApprove: Bool

    var id: String { token }
    var isUploadLink: Bool { kind == "upload" }

    init?(_ value: HproseValue) {
        guard let record = value.mapValue, let token = record["token"]?.stringValue else { return nil }
        self.token = token
        path = record["path"]?.stringValue ?? "/"
        kind = record["kind"]?.stringValue ?? "file"
        createdAt = record["created_at"]?.stringValue ?? ""
        expiresAt = record["expires_at"]?.stringValue ?? ""
        maxViewers = Int(record["max_viewers"]?.intValue ?? 0)
        viewersUsed = Int(record["viewers_used"]?.intValue ?? 0)
        exhausted = record["exhausted"]?.boolValue ?? false
        passwordProtected = record["password_protected"]?.boolValue ?? false
        maxBytes = record["max_bytes"]?.intValue ?? 0
        autoApprove = record["auto_approve"]?.boolValue ?? false
    }
}

struct StorageSettings: Codable, Sendable {
    let maxBytes: Int64
    let maxGB: Int64
    private(set) var usedBytes: Int64
    private(set) var objectCount: Int64
    private(set) var usageAvailable: Bool
    let restartRequired: Bool
    // The port Leither listens on. Optional so settings cached before it
    // existed still decode, and absent from older nodes.
    let leitherPort: Int64?
    // Whether visitors get HTTPS downloads, and the port to forward for them.
    // Optional for the same reasons; nil means the node did not say.
    let httpsDownloads: Bool?
    let httpsDownloadPort: Int64?

    init(_ record: [String: HproseValue]) {
        maxBytes = record["storage_max_bytes"]?.intValue ?? 0
        maxGB = record["storage_max_gb"]?.intValue ?? 0
        usedBytes = record["used_bytes"]?.intValue ?? 0
        objectCount = record["object_count"]?.intValue ?? 0
        usageAvailable = record["usage_available"]?.boolValue ?? false
        restartRequired = record["restart_required"]?.boolValue ?? false
        leitherPort = record["leither_port"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
        httpsDownloads = record["https_downloads"]?.boolValue
        httpsDownloadPort = record["https_download_port"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
    }

    func preservingUsage(from cached: Self?) -> Self {
        guard !usageAvailable, let cached, cached.usageAvailable else { return self }
        var latest = self
        latest.usedBytes = cached.usedBytes
        latest.objectCount = cached.objectCount
        latest.usageAvailable = true
        return latest
    }
}

struct OwnerProfile: Codable, Sendable {
    let displayName: String
    let bio: String
    let avatarCID: String
    let avatarMediaType: String

    init(_ record: [String: HproseValue]) {
        displayName = record["display_name"]?.stringValue ?? ""
        bio = record["bio"]?.stringValue ?? ""
        avatarCID = record["avatar_cid"]?.stringValue ?? ""
        avatarMediaType = record["avatar_media_type"]?.stringValue ?? ""
    }
}

/// A video conversion the node accepted and then could not finish: the
/// original's name and why (video_convert.go).
struct ConversionFailure: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let error: String

    init?(_ value: HproseValue) {
        guard let record = value.mapValue, let id = record["id"]?.stringValue else { return nil }
        self.id = id
        name = record["name"]?.stringValue ?? ""
        error = record["error"]?.stringValue ?? ""
    }
}

/// A file an anonymous sender delivered over an upload link, waiting for the
/// owner to accept it. `destination` is empty when the link that admitted it has
/// since been revoked or expired, and the owner then has to name a folder.
struct PendingDelivery: Identifiable, Hashable, Sendable {
    let pendingPath: String
    let token: String
    let displayName: String
    let kind: String
    let size: Int64
    let destination: String
    /// When the node discards it unless it is kept.
    let discardAt: Date?

    var id: String { pendingPath }

    init?(_ value: HproseValue) {
        guard let record = value.mapValue, let pendingPath = record["pending_path"]?.stringValue else { return nil }
        self.pendingPath = pendingPath
        token = record["token"]?.stringValue ?? ""
        displayName = record["display_name"]?.stringValue ?? (pendingPath as NSString).lastPathComponent
        kind = record["kind"]?.stringValue ?? "file"
        size = record["plaintext_size"]?.intValue ?? 0
        destination = record["destination"]?.stringValue ?? ""
        discardAt = record["discard_at"]?.intValue.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }
}
