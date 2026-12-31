import CryptoKit
import Foundation

/// A resumable handle is scoped to the enrolled device and storage area by the
/// node. Callers must also match the immutable local content and target path.
struct UploadCheckpoint: Codable, Sendable {
    let uploadID: String
    let scratchMID: String
    let targetPath: String
    let size: Int64
}

enum UploadCancellationResult: Sendable { case cancelled, saving, pending }

/// Every LifeDrive entry the app calls, in one place.
///
/// It mirrors `apps/inoku-web-demo/src/leitherClient.ts` deliberately: the two
/// clients talk to the same MApp, so where the web client has learned something
/// -- that a file is read over `/mm/` rather than through RPC frames, that an
/// upload's chunk size adapts, that a share password is digested by the client
/// because the interpreter has no SHA-256 -- the phone does the same thing
/// rather than a different one.
actor DriveClient {
    private let session: LeitherSession
    private let endpoint: NodeEndpoint
    private let nodeID: String
    let reachabilityNodeID: String
    private let household: HouseholdClient?
    private let storageArea: String
    private(set) var stagesBackupsOnNode = false
#if DEBUG
    private(set) var previewReadBytes: Int = 0
#endif
    /// The drive's MiMei id, which every `/mm/` read is addressed by.
    ///
    /// Remembered across launches for the same reason the listing is: it names
    /// the drive, not a session, so it does not change between one launch and
    /// the next. Held only in memory it was empty until `drive_open` answered,
    /// and `fileURL` returns nil while it is -- so with the listing now on
    /// screen before that call finishes, every cover and preview asked for in
    /// those first moments failed and, being a `.task(id:)` that had already
    /// run, was never asked for again.
    private var driveMID: String {
        didSet {
            guard !driveMID.isEmpty, driveMID != oldValue else { return }
            UserDefaults.standard.set(driveMID, forKey: Self.midKey(nodeID))
        }
    }

    init(identity: DeviceIdentity, backups: Bool = false) {
        storageArea = backups ? "backups" : "files"
        let cacheID = identity.cacheIdentity + (backups ? ".backups" : ".files")
        nodeID = cacheID
        reachabilityNodeID = identity.nodeID
        household = identity.household.map(HouseholdClient.init)
        endpoint = NodeEndpoint.of(identity.nodeID)
        session = LeitherSession(endpoint: endpoint)
        driveMID = backups ? "" : (identity.household?.driveMID ?? UserDefaults.standard.string(forKey: Self.midKey(cacheID)) ?? "")
    }

    private static func midKey(_ nodeID: String) -> String { "lifedrive.drive-mid.\(nodeID)" }

    /// Forgets the drive this phone was reading, when the identity goes.
    static func forgetDrive(nodeID: String) {
        for suffix in ["", ".files", ".backups"] { UserDefaults.standard.removeObject(forKey: midKey(nodeID + suffix)) }
    }

    // MARK: - Calls

    /// Runs an authenticated entry, signing in first if needed. A refusal that
    /// names the session drops it, so the next call opens a new one rather than
    /// repeating a dead sid.
    private func run(_ entry: String, _ values: [String: String] = [:], arguments: [HproseValue] = [],
                     timeout: TimeInterval = 45, binaryChunk: Bool = false) async throws -> [String: HproseValue] {
        var values = values
        if values["operation_id"] == nil { values["operation_id"] = UUID().uuidString }
        if ["object_move", "object_copy", "object_trash", "object_purge", "trash_restore"].contains(entry),
           let path = values["source_path"] ?? values["trash_path"] ?? values["path"], let expected = objectVersions[path] {
            for (key, value) in expected { values[key] = value }
        }
        let fields = values
        do {
            if household != nil { return try await attempt(entry, fields, arguments: arguments, timeout: timeout, binaryChunk: binaryChunk) }
            return try await NodeConnection.shared.request(node: reachabilityNodeID, replayable: NodeConnection.readOnly(entry)) {
                try await self.attempt(entry, fields, arguments: arguments, timeout: timeout)
            }
        } catch let error as LifeDriveError where error.isAuthenticationFailure {
            await session.invalidate()
            throw error
        } catch let error as HproseError {
            throw Self.failure(error, afterTransport: nil)
        }
    }

    func probeNode() async throws {
        if let household { try await household.probeNode(); return }
        guard let node = await endpoint.current() else { throw URLError(.cannotFindHost) }
        do {
            let reply = try await HproseClient(endpoint: node, timeout: 8).invoke("GetVar", [.string(""), .string("hostid")])
            guard reply.stringValue == reachabilityNodeID else { throw URLError(.cannotConnectToHost) }
        } catch { await endpoint.retire(); throw error }
    }

    func nodeName() async throws -> String {
        if let household { return try await household.nodeName() }
        guard let node = await endpoint.current() else { throw LifeDriveError.node("lifedrive.node.unresolved") }
        return try await HproseClient(endpoint: node, timeout: 8).nodeName()
    }

    /// What a failure from the node means to the app.
    ///
    /// A node that answers and a node that cannot be reached are not the same
    /// failure, and telling them apart matters: lumping them together once sent
    /// someone to look at their network for an application that was simply out
    /// of date. `afterTransport` carries the first failure's reason when this is
    /// the second try, since that one is the fault worth naming.
    private static func failure(_ error: HproseError, afterTransport reason: String?) -> LifeDriveError {
        switch error {
        case .offline:
            return LifeDriveError.node("lifedrive.device.offline")
        case .transport(let again):
            return LifeDriveError(code: "lifedrive.node.unreachable", detail: reason ?? again)
        case .remote(let message):
            // An entry the node has never heard of means it is running a
            // LifeDrive older than this app needs.
            return message.contains("unknown LifeDrive entry")
                ? LifeDriveError.node("lifedrive.node.outdated")
                : LifeDriveError.node(message)
        case .malformedResponse:
            return LifeDriveError.node("lifedrive.node.unreadable")
        }
    }

    /// One try, on whatever address is currently resolved.
    private func attempt(_ entry: String, _ values: [String: String], arguments: [HproseValue],
                         timeout: TimeInterval, binaryChunk: Bool = false) async throws -> [String: HproseValue] {
        if let household {
            let chunk: Data? = arguments.first.flatMap { if case .bytes(let data) = $0 { return data }; return nil }
            var scoped = values
            scoped["storage_area"] = storageArea
            let result = try await household.call(entry, scoped, chunk: chunk, binaryChunk: binaryChunk)
            guard !(storageArea == "backups" || ["drive_open", "drive_list", "access_check", "trash_list", "upload_begin", "upload_complete"].contains(entry)) || result["storage_area"]?.stringValue == storageArea else { throw HouseholdError(L("Update your LifeDrive node to use separate Files and backup storage.")) }
            let rows = (result["objects"]?.listValue ?? []) + (result["object"].map { [$0] } ?? [])
            for row in rows {
                if let id = row["logical_id"]?.stringValue, let revision = row["revision"]?.stringValue,
                   let path = row["trash_path"]?.stringValue ?? row["path"]?.stringValue {
                    objectVersions[path] = ["logical_id": id, "expected_revision": revision]
                }
            }
            return result
        }
        guard storageArea == "files" else { throw HouseholdError(L("Pair a household node to use separate backup storage.")) }
        return try await endpoint.attempt { node in
            var request = values
            request["sid"] = try await session.sessionID()
            return try await HproseClient(endpoint: node, timeout: timeout, reachabilityNodeID: reachabilityNodeID)
                .runMApp(entry, request: request, arguments: arguments)
        }
    }

    /// Runs a public entry. A share visitor and a QR hand-off carry no session
    /// at all, so these must not open one.
    private func runPublic(_ entry: String, _ values: [String: String] = [:]) async throws -> [String: HproseValue] {
        guard let node = await endpoint.current() else { throw LifeDriveError.node("lifedrive.node.unresolved") }
        return try await HproseClient(endpoint: node).runMApp(entry, request: values)
    }

    func householdCall(_ op: String, _ values: [String: String] = [:]) async throws -> [String: HproseValue] {
        guard let household else { throw HouseholdError(L("Pair a household node to manage devices.")) }
        return try await household.call(op, values)
    }

    func signOut() async {
        await session.close()
    }

    func nodeURL() async -> URL? { await endpoint.current() }

    // MARK: - Opening the drive

    @discardableResult
    func openDrive() async throws -> String {
        let checked = try await run("access_check", ["action": "view", "resource_kind": "drive", "resource_id": "lifeDrive"])
        guard checked["allowed"]?.boolValue == true else { throw LifeDriveError.node("lifedrive.auth.not_owner") }
        let opened = try await run("drive_open")
        // A blank answer does not unseat what the phone already knows: the id
        // it is holding came from this same node and still addresses the drive.
        let named = checked["drive_mid"]?.stringValue ?? opened["drive_mid"]?.stringValue ?? ""
        if !named.isEmpty { driveMID = named }
        return driveMID
    }

    func health() async throws -> (version: String, nodeID: String) {
        let record = try await run("health")
        return (record["server_version"]?.stringValue ?? "", record["node_id"]?.stringValue ?? "")
    }

    // MARK: - Reading

    private func tagged(_ value: HproseValue) -> DriveObject? {
        guard var object = DriveObject(value) else { return nil }
        object.storageArea = storageArea
        return object
    }

    func copyBackupToFiles(_ path: String, to parent: String, named name: String) async throws {
        _ = try await run("backup_copy_to_files", ["source_path": path, "destination_parent": parent, "name": name])
    }

    private var objectVersions: [String: [String: String]] = [:]
    private func pagedListing(_ entry: String, requireComplete: Bool, values: [String: String] = [:]) async throws -> [DriveObject] {
        for attempt in 0..<3 {
            do {
                return try await listingPass(entry, requireComplete: requireComplete, values: values)
            } catch let error as HouseholdError where error.message == "catalog_cursor_changed: restart listing" {
                // Uploads from any device can invalidate the cursor between pages.
                // Start again with an empty listing rather than retaining stale
                // files or mixing rows from different catalog revisions.
                if attempt < 2 { try await Task.sleep(for: .milliseconds(250 * (attempt + 1))) }
            }
        }
        throw ListingChangedError()
    }

    private func listingPass(_ entry: String, requireComplete: Bool, values: [String: String]) async throws -> [DriveObject] {
        var cursor = "", seen = Set<String>(), objects: [DriveObject] = []
        repeat {
            var page = values
            if !cursor.isEmpty { page["cursor"] = cursor }
            let record = try await run(entry, page)
            if entry == "drive_list" { stagesBackupsOnNode = storageArea == "backups" && record["node_staging"]?.intValue == 1 }
            guard let rows = record["objects"]?.listValue else { throw HouseholdError(L("The node did not return a file listing.")) }
            objects.append(contentsOf: rows.compactMap { tagged($0) })
            cursor = record["next_cursor"]?.stringValue ?? ""
            if cursor.isEmpty && requireComplete && record["truncated"]?.boolValue == true { throw HouseholdError(L("The node returned an incomplete listing.")) }
            if !cursor.isEmpty && !seen.insert(cursor).inserted { throw HouseholdError(L("The node repeated a listing page.")) }
            try Task.checkCancellation()
        } while !cursor.isEmpty
        // Preserve the catalog row and ordering when the final page repeats
        // an ancestor folder for a staged upload.
        return DriveObject.uniqueListing(objects)
    }

    func list(requireComplete: Bool = false) async throws -> [DriveObject] {
        return try await pagedListing("drive_list", requireComplete: requireComplete)
    }

    /// Discover chat indexes without re-listing every photo and month file.
    func chatArchiveObjects(app: String) async throws -> [DriveObject] {
        let indexes = try await pagedListing("drive_search", requireComplete: true, values: ["query": "index.json.enc"])
        var files: [DriveObject] = []
        for index in indexes where index.displayName == "index.json.enc" {
            let parts = index.path.split(separator: "/")
            guard parts.count == 4, parts[1] == app else { continue }
            if let current = try await backupObject(at:index.path), let key = try await backupObject(at: index.parentPath + "/key.json") {
                files += [current, key]
            }
        }
        return files
    }

    /// Capability metadata is sufficient to upload; never list the whole tree
    /// merely to discover whether this node supports durable backup staging.
    func prepareBackupUploads() async throws {
        guard storageArea == "backups", household != nil else {
            throw HouseholdError(L("Pair a household node to use separate backup storage."))
        }
        let record = try await run("health")
        stagesBackupsOnNode = record["node_staging"]?.intValue == 1
        guard stagesBackupsOnNode else {
            throw HouseholdError(L("Update your LifeDrive node to enable upload-first backups."))
        }
    }

    /// Recover one deterministic target after a lost receipt. The node resolves
    /// this path through its catalog index (or accepted-ingress receipt).
    func backupObject(at path: String) async throws -> DriveObject? {
        do {
            var record = try await run("file_get_info", ["path": path])
            if record["parent_path"] == nil { record["parent_path"] = .string((path as NSString).deletingLastPathComponent) }
            guard let object = tagged(.map(record)), object.path == path else {
                throw HouseholdError(L("The node did not confirm the uploaded file."))
            }
            return object
        } catch let error as HouseholdError where error.message == "lifedrive.file.not_found" {
            return nil
        }
    }

    func chatBackupJSON(app: String, name: String) async throws -> Data? {
        guard let object = try await backupObject(at: "/\(app)/\(name).json") else { return nil }
        guard object.size > 0, object.size <= 65536 else {
            throw HouseholdError(L("This chat backup file is damaged."))
        }
        return try await readRange(object.readPath, offset: 0, count: object.size, contentID: object.contentID)
    }

    func setChatBackup(_ enabled: Bool, app: String) async throws {
        try await prepareBackupUploads()
        let existing = try await backupObject(at: "/\(app)/control.json")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("control.json")
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "backup": enabled,
            "updated_at": ISO8601DateFormatter().string(from: Date())])
        try data.write(to: file)
        _ = try await upload(file, into: "/\(app)", kind: "file",
                             replacingContentID: existing?.contentID) { _ in }
        // This account-level operation returns queue metadata, not storage_area.
        if let household { _ = try await household.call("backups.commit", ["storage_area": "backups"]) }
    }

    func listTrash() async throws -> [DriveObject] {
        return try await pagedListing("trash_list", requireComplete: true)
    }

    /// The node's shared, authenticated thumbnail for a video or photo. A pending
    /// reply queues work on the node; this request never downloads the file or
    /// waits for a decoder. The operation is named for the videos it first
    /// served; it makes photo thumbnails too.
    ///
    /// Covers asked for within a few milliseconds travel as one request (`thumbnails`).
    func nodeThumbnail(for object: DriveObject) async throws -> NodeThumbnail {
        guard household != nil, !object.contentID.isEmpty else { return .unavailable }
        let source = ThumbnailSource(group: "files|\(storageArea)|\(driveMID)", checksContentID: true,
            send: { [self] items in
                try await run("thumbnails", ["items": ThumbnailBatcher.json(items)])["thumbnails"]?.listValue ?? []
            },
            single: { [self] item in
                try NodeThumbnail.parse(try await run("video_poster", ["path": item.path, "content_id": item.contentID]), contentID: item.contentID)
            })
        return try await ThumbnailBatcher.shared.request(source, ThumbnailItem(path: object.readPath, contentID: object.contentID))
    }

    /// Household catalog files use the node's immutable /ipfs/<cid> gateway.
    /// Legacy drives retain their /mm/<mid>:<version>/<path> URL.
    func fileURL(for path: String, version: String = "last", contentID: String = "") async -> URL? {
        if let household {
            return try? await household.fileURL(path, area: storageArea, contentID: contentID)
        }
        guard !driveMID.isEmpty, let node = await endpoint.current() else { return nil }
        let encoded = path.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        return URL(string: "\(node.absoluteString)/mm/\(driveMID):\(version)/\(encoded)")
    }

    // MARK: - Writing

    /// Download chunks use the signed transport so the system can own each
    /// request and the expected content ID is checked on every resumed read.
    func downloadRange(_ object: DriveObject, offset: Int64, count: Int64) async throws -> Data {
        let reply = try await run("file_read", ["path": object.readPath, "start": String(offset),
            "count": String(count), "content_id": object.contentID])
        if let received = reply["content_id"]?.stringValue, !object.contentID.isEmpty, received != object.contentID {
            throw HouseholdError(L("The file changed. Refresh the folder and download again."))
        }
        if case .bytes(let data) = reply["bytes"] { return data }
        guard let encoded = reply["bytes"]?.stringValue, let data = Data(base64Encoded: encoded) else {
            throw HouseholdError(L("The node could not read this file range."))
        }
        return data
    }

    /// Bounded reads for the Files extension, tied to this client's credential.
    func readRange(_ path: String, offset: Int64, count: Int64, contentID: String = "") async throws -> Data {
        guard offset >= 0, count > 0, count <= 1 << 20 else {
            throw HouseholdError(L("This file cannot be read through Files."))
        }
        if let household { return try await household.fileRange(path, start: offset, count: count, area: storageArea, contentID: contentID) }
        let result = try await run("file_read", ["path": path, "start": String(offset), "count": String(min(count, 524_288))])
        guard case .bytes(let bytes) = result["bytes"] else { throw HouseholdError(L("The node could not read this file range.")) }
        return bytes
    }

    func readContents(_ object: DriveObject) async throws -> Data {
        if let household {
            return try await household.fileContents(object.readPath, size: object.size, area: storageArea, contentID: object.contentID)
        }
        var data = Data()
        while Int64(data.count) < object.size {
            try Task.checkCancellation()
            let part = try await readRange(object.readPath, offset: Int64(data.count), count: min(1 << 20, object.size - Int64(data.count)), contentID: object.contentID)
            guard !part.isEmpty else { throw HouseholdError(L("The node could not read this file range.")) }
            data.append(part)
        }
        return data
    }

    /// Bounded preview ranges use the listed CID directly. Pending ingress and
    /// legacy files retain the signed 512 KiB read path.
    func readPreviewRange(_ path: String, offset: Int64, count: Int64, contentID: String = "") async throws -> Data {
        guard offset >= 0, count > 0, count <= 524_288 else { throw HouseholdError(L("Invalid preview range.")) }
        if let household { return try await household.fileRange(path, start: offset, count: count, area: storageArea, contentID: contentID) }
        let result = try await run("file_read", ["path": path, "start": String(offset), "count": String(count)])
        let bytes: Data?
        if case .bytes(let data) = result["bytes"] { bytes = data }
        else { bytes = result["bytes"]?.stringValue.flatMap { Data(base64Encoded: $0) } }
        guard let bytes, bytes.count <= Int(count) else { throw HouseholdError(L("Invalid preview response.")) }
#if DEBUG
        previewReadBytes += bytes.count
#endif
        return bytes
    }

    func createFolder(named name: String, in parentPath: String) async throws -> DriveObject? {
        let record = try await run("folder_create", ["name": name, "parent_path": parentPath])
        return (record["object"].flatMap { tagged($0) })
    }

    func move(_ path: String, to parent: String, named name: String) async throws {
        _ = try await run("object_move", ["source_path": path, "destination_parent": parent, "name": name])
    }

    func copy(_ path: String, to parent: String, named name: String) async throws {
        _ = try await run("object_copy", ["source_path": path, "destination_parent": parent, "name": name])
    }

    func trash(_ path: String) async throws {
        _ = try await run("object_trash", ["path": path])
    }

    func restore(_ trashPath: String, to parent: String, named name: String) async throws {
        _ = try await run("trash_restore", ["trash_path": trashPath, "destination_parent": parent, "name": name])
    }

    func purge(_ trashPath: String) async throws {
        _ = try await run("object_purge", ["trash_path": trashPath])
    }

    /// Uploads one file in chunks, growing or shrinking them by how fast the
    /// last one went. The staging MiMei is marked with a fresh token so two
    /// uploads at once cannot share one. Queued Files uploads and backups
    /// persist checkpoints and resume a device-bound handle; callers without
    /// checkpoint storage abort on failure.
    func upload(_ fileURL: URL, into parentPath: String, kind: String,
                replacingContentID: String? = nil,
                validateAccess: @Sendable () throws -> Void = {},
                resuming: UploadCheckpoint? = nil,
                checkpoint: (@Sendable (UploadCheckpoint?) async -> Void)? = nil,
                confirmedProgress: (@Sendable (Int64, Int64) async -> Void)? = nil,
                beforeComplete: @Sendable () async throws -> Void = {},
                progress: @Sendable (Double) -> Void) async throws -> DriveObject? {
        try Task.checkCancellation()
        try validateAccess()
        if storageArea == "backups" && !stagesBackupsOnNode {
            throw HouseholdError(L("Update your LifeDrive node to enable upload-first backups."))
        }
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let size = Int64((try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0)
        let name = fileURL.lastPathComponent
        let expectedPath = (parentPath == "/" ? "" : parentPath) + "/" + name
        var resumedOffset: Int64 = 0
        var held: UploadCheckpoint?
        if let resuming, let household, checkpoint != nil,
           resuming.targetPath == expectedPath, resuming.size == size {
            do {
                // Ask the node rather than trust a locally saved offset: the
                // last write may have arrived even when its reply was lost.
                let status = try await household.call("upload_status", [
                    "upload_id": resuming.uploadID, "storage_area": storageArea,
                ])
                guard status["size"]?.intValue == size,
                      let offset = status["next_offset"]?.intValue, offset >= 0, offset <= size else {
                    throw HouseholdError(L("The node returned invalid upload progress."))
                }
                if storageArea != "backups" || status["node_staging"]?.boolValue == true {
                    resumedOffset = offset
                    held = resuming
                } else {
                    // Legacy MiMei handles cannot become fast disk transfers.
                    // Leave their cleanup to node expiry, off the upload path.
                    await checkpoint?(nil)
                }
            } catch let error as HouseholdError where error.message == "upload expired or belongs to another device" {
                await checkpoint?(nil)
            }
        }
        let begun: [String: HproseValue]
        if let held {
            begun = ["upload_id": .string(held.uploadID), "scratch_mid": .string(held.scratchMID),
                     "target_path": .string(held.targetPath)]
        } else {
            begun = try await run("upload_begin", [
                "parent_path": parentPath, "name": name, "size": String(size), "upload_token": freshToken(),
                "expected_content_id": replacingContentID ?? "",
                "node_staging": storageArea == "backups" ? "1" : "0",
            ])
        }
        guard let uploadID = begun["upload_id"]?.stringValue else {
            throw LifeDriveError.node("lifedrive.upload.begin_failed")
        }
        let scratchMID = begun["scratch_mid"]?.stringValue ?? ""
        let targetPath = begun["target_path"]?.stringValue ?? ""
        if household != nil {
            // Persist before the first chunk, including if cancellation raced
            // the successful begin reply. No authority secrets are saved here.
            await checkpoint?(UploadCheckpoint(uploadID: uploadID, scratchMID: scratchMID,
                                                targetPath: expectedPath, size: size))
        }
        let minimum = Int(begun["min_chunk_size"]?.intValue ?? 262_144)
        let maximum = Int(begun["max_chunk_size"]?.intValue ?? 4 << 20)
        // A node that takes binary chunks advertises how large one may be. Files then start at 4 MiB and
        // adapt within [256 KiB, that limit]: double after a request under 1.5 s, halve after one over 4 s.
        // The earlier rule wanted a reply under 500 ms, which no request achieves, so large files stayed
        // small. Other nodes keep a fixed 2 MiB for Files, as TweetWeb's attachment upload sends, and
        // backups keep their own adaptive size.
        let binaryMaximum = begun["binary_chunks"]?.intValue == 1
            ? min(16 << 20, max(262_144, Int(begun["binary_max_chunk_size"]?.intValue ?? 4 << 20))) : 0
        let adaptsFiles = !stagesBackupsOnNode && binaryMaximum > 0
        var chunkSize = adaptsFiles ? min(binaryMaximum, 4 << 20)
            : stagesBackupsOnNode ? maximum : max(minimum, min(maximum, 2 << 20))
        // A small photo fits in the node's existing request limit. Avoid a
        // fresh round trip for each 1 MB when one bounded request is enough.
        if household != nil, size > 0, size <= Int64(maximum) {
            chunkSize = max(minimum, Int(size))
        }
        var offset = max(resumedOffset, begun["next_offset"]?.intValue ?? 0)
        guard offset >= 0, offset <= size else { throw LifeDriveError.node("lifedrive.upload.invalid_offset") }
        do {
            await confirmedProgress?(offset, size)
            while offset < size {
                try Task.checkCancellation()
                try validateAccess()
                try handle.seek(toOffset: UInt64(offset))
                let chunk = try handle.read(upToCount: chunkSize) ?? Data()
                if chunk.isEmpty { break }
                let startedAt = Date()
                let finalChunk = stagesBackupsOnNode && offset + Int64(chunk.count) == size
                let written = try await run("upload_write", [
                    "upload_id": uploadID, "offset": String(offset),
                    "finish_upload": finalChunk ? "1" : "0", "kind": kind,
                    "defer_conversion": storageArea == "backups" ? "1" : "0",
                ], arguments: [.bytes(chunk)], timeout: 600, binaryChunk: begun["binary_chunks"]?.intValue == 1)
                guard let next = written["next_offset"]?.intValue, next > offset, next <= size else {
                    throw LifeDriveError.node("lifedrive.upload.invalid_offset")
                }
                offset = next
                let elapsed = Date().timeIntervalSince(startedAt)
                if stagesBackupsOnNode {
                    if chunk.count == chunkSize && elapsed < 0.5 { chunkSize = min(maximum, chunkSize * 2) }
                    else if elapsed > 3 { chunkSize = max(minimum, chunkSize / 2) }
                } else if adaptsFiles {
                    if chunk.count == chunkSize && elapsed < 1.5 { chunkSize = min(binaryMaximum, chunkSize * 2) }
                    else if elapsed > 4 { chunkSize = max(262_144, chunkSize / 2) }
                }
                progress(Double(offset) / Double(max(1, size)))
                await confirmedProgress?(offset, size)
                if finalChunk, ["staged", "committed"].contains(written["storage_state"]?.stringValue ?? ""),
                   let object = written["object"].flatMap({ tagged($0) }), object.path == expectedPath {
                    await checkpoint?(nil)
                    progress(1)
                    return object
                }
            }
            try Task.checkCancellation()
            try validateAccess()
            try await beforeComplete()
            try Task.checkCancellation()
            var completed: [String: HproseValue]
            var finalizeDelay = 0.25
            repeat {
                try Task.checkCancellation()
                try validateAccess()
                completed = try await run("upload_complete", [
                    "upload_id": uploadID, "scratch_mid": scratchMID, "target_path": targetPath,
                    "size": String(size), "mime_type": mediaType(for: name), "kind": kind,
                    "expected_content_id": replacingContentID ?? "", "defer_finalize": "1",
                    "defer_conversion": storageArea == "backups" ? "1" : "0",
                ], timeout: 600)
                if completed["state"]?.stringValue == "finalizing" {
                    try await Task.sleep(for: .seconds(finalizeDelay))
                    finalizeDelay = min(2, finalizeDelay * 2)
                }
            } while completed["state"]?.stringValue == "finalizing"
            await checkpoint?(nil)
            progress(1)
            return completed["object"].flatMap { tagged($0) }
        } catch {
            // Queued uploads retain their device-bound handle across suspension and
            // network failures. The next pass reconciles the confirmed offset;
            // unused handles expire on the node. Uncheckpointed uploads abort.
            if household != nil && checkpoint != nil { throw error }
            // A cancelled URLSession task cannot send its own abort. Drain an
            // independent cleanup before sign-out or the next upload proceeds.
            await Task.detached(priority: .utility) { [self] in
                _ = try? await run("upload_abort", ["upload_id": uploadID, "scratch_mid": scratchMID])
            }.value
            throw error
        }
    }

    /// Keep an uncertain cancellation durable; accepted data belongs to the
    /// node's save queue and must never be reported as cancelled.
    func abortUpload(_ checkpoint: UploadCheckpoint, completionRequested: Bool) async -> UploadCancellationResult {
        do {
            let reply = try await run("upload_abort", ["upload_id": checkpoint.uploadID,
                                                       "scratch_mid": checkpoint.scratchMID], timeout: 10)
            switch reply["state"]?.stringValue {
            case "aborted": return .cancelled
            case "staged", "committed": return .saving
            default: return .pending
            }
        } catch let error as HouseholdError where error.message == "upload expired or belongs to another device" {
            if !completionRequested { return .cancelled }
            if let status = try? await run("upload_status", ["upload_id": checkpoint.uploadID], timeout: 10),
               status["next_offset"]?.intValue == checkpoint.size { return .saving }
            return .pending
        } catch { return .pending }
    }

    // MARK: - Sharing

    func shares() async throws -> [ShareRecord] {
        let record = try await run("share_list")
        return (record["shares"]?.listValue ?? []).compactMap(ShareRecord.init)
    }

    /// Publishes a link. `kind` is "file", "folder" or "upload"; an upload link
    /// names the folder that receives files and, unlike a share, may not be
    /// published without a password, because it is a write path open to anyone
    /// holding it.
    /// A file or folder share may never expire (`expires` nil) and may have no
    /// download limit (`maxViewers` 0); an upload link always has both.
    func createShare(path: String, kind: String, expires: Date?, maxViewers: Int,
                     password: String, maxBytes: Int64, autoApprove: Bool = false, networkDriveID: String? = nil) async throws -> ShareRecord? {
        let token = freshToken()
        var values = [
            "token": token, "path": path, "kind": kind,
            "expires_at": expires.map { ISO8601DateFormatter().string(from: $0) } ?? "",
            "max_viewers": String(maxViewers),
            "password_hash": password.isEmpty ? "" : Self.passwordDigest(token: token, password: password),
            "max_bytes": String(maxBytes),
        ]
        if autoApprove { values["auto_approve"] = "1" }
        let record: [String: HproseValue]
        if let networkDriveID {
            values["id"] = networkDriveID
            record = try await householdCall("network.share_create", values)
        } else {
            record = try await run("share_create", values)
        }
        return record["share"].flatMap(ShareRecord.init)
    }

    func revokeShare(_ token: String) async throws {
        let result = try await run("share_revoke", ["token": token])
        guard result["token"]?.stringValue == token, result["revoked"]?.boolValue == true else {
            throw HouseholdError(L("The link could not be revoked."))
        }
    }

    /// A bounded bare CID, never an arbitrary IPFS/MFS path. Leither validates
    /// its multihash before pinning. Accept CIDv0 and base32/base58btc CIDv1.
    static func validSharedCID(_ cid: String) -> Bool {
        let base58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
        if cid.hasPrefix("Qm") { return cid.count == 46 && cid.allSatisfy { base58.contains($0) } }
        if cid.hasPrefix("b") { return (10...128).contains(cid.count) && cid.dropFirst().allSatisfy { "abcdefghijklmnopqrstuvwxyz234567".contains($0) } }
        if cid.hasPrefix("z") { return (10...128).contains(cid.count) && cid.dropFirst().allSatisfy { base58.contains($0) } }
        return false
    }

    /// Retain immutable blocks on the recipient's node. No phone upload is involved.
    func pinSharedCID(_ cid: String, name: String) async throws {
        guard Self.validSharedCID(cid) else { throw HouseholdError(L("Invalid IPFS CID.")) }
        if let household {
            let result = try await household.call("ipfs_pin", ["cid": cid, "name": name])
            guard result["pinned"]?.boolValue == true else {
                throw HouseholdError(L("The node did not confirm that this file was pinned."))
            }
        } else {
            let sid = try await session.sessionID()
            guard let node = await endpoint.current() else { throw LifeDriveError.node("lifedrive.node.unresolved") }
            _ = try await HproseClient(endpoint: node).invoke("IpfsPinAdd", [
                .string(sid), .bool(true), .string("/ipfs/" + cid),
            ])
            do { _ = try await run("ipfs_import", ["cid": cid, "name": name]) }
            catch { throw HouseholdError(L("The CID was pinned, but could not be added to Files. Update your node or choose another name, then retry. {0}", error.localizedDescription)) }
        }
    }

    /// The digest the node compares. It is SHA-256 of "<token>:<password>",
    /// computed here because the MApp's interpreter has no crypto/sha256 -- the
    /// node never sees the password. Salting with the share's own token means
    /// one password on two links stores two different hashes.
    static func passwordDigest(token: String, password: String) -> String {
        SHA256.hash(data: Data("\(token):\(password)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Resolves a link the way a visitor does, with no session. Used to preview
    /// what a recipient will see before the owner sends the link on.
    func openShare(token: String, password: String) async throws -> (name: String, url: URL?) {
        let record = try await runPublic("share_open", [
            "token": token, "viewer": viewerToken(),
            "password_hash": password.isEmpty ? "" : Self.passwordDigest(token: token, password: password),
        ])
        let name = record["name"]?.stringValue ?? ""
        guard let mid = record["share_mid"]?.stringValue, !mid.isEmpty,
              let node = await endpoint.current() else { return (name, nil) }
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        return (name, URL(string: "\(node.absoluteString)/mm/\(mid):last/\(encoded)"))
    }

    // MARK: - Confirming what was sent

    /// What anonymous senders delivered and nobody has agreed to yet. An upload
    /// link is the one write path open without a device key, so a delivery waits
    /// in the drive's holding area until the owner decides. See
    /// `pending_entries.go`.
    func pendingDeliveries() async throws -> [PendingDelivery] {
        let record = try await run("pending_list")
        return (record["deliveries"]?.listValue ?? []).compactMap(PendingDelivery.init)
    }

    /// Conversions the node accepted and then could not finish. It keeps each
    /// until the person dismisses it. See `video_convert.go`.
    func conversionFailures() async throws -> [ConversionFailure] {
        let record = try await householdCall("video.convert_failures")
        return (record["failures"]?.listValue ?? []).compactMap(ConversionFailure.init)
    }

    func dismissConversionFailure(_ id: String) async throws {
        _ = try await householdCall("video.convert_dismiss", ["id": id])
    }

    /// `destinationParent` overrides the folder the link named, which is the
    /// only way to accept a delivery whose link is gone.
    @discardableResult
    func acceptDelivery(_ pendingPath: String, destinationParent: String = "") async throws -> String {
        let record = try await run("pending_accept", [
            "pending_path": pendingPath, "destination_parent": destinationParent,
        ])
        return record["destination_path"]?.stringValue ?? ""
    }

    func rejectDelivery(_ pendingPath: String) async throws {
        _ = try await run("pending_reject", ["pending_path": pendingPath])
    }

    // MARK: - Signing a browser in

    /// Deposits the sealed passport the scanned browser is waiting for.
    ///
    /// It runs on this phone's own session, which is what makes it meaningful:
    /// the hand-off MiMei is authored by the owner's key, so Leither admits this
    /// write only from the owner. See docs/LIFEDRIVE_QR_LOGIN.md.
    func depositQRLogin(for request: QRLoginEnvelope.Request, identity: DeviceIdentity) async throws {
        // Short, because the browser cannot renew it: when it lapses the owner
        // scans again, which is the cost of the browser holding no key.
        let passport = try DeviceIdentityStore.passport(validFor: 15)
        let sealed = try QRLoginEnvelope.seal(passport: passport, identity: identity, for: request)
        _ = try await run("qr_login_deposit", ["token": request.token, "sealed": sealed])
    }

    // MARK: - Settings

    func storage() async throws -> StorageSettings {
        StorageSettings(try await run("storage_get"))
    }

    func setStorageLimit(gb: Int) async throws -> StorageSettings {
        StorageSettings(try await run("storage_set_limit", ["storage_max_gb": String(gb)]))
    }

    func profile() async throws -> OwnerProfile {
        let record = try await run("profile_get")
        return OwnerProfile(record["profile"]?.mapValue ?? [:])
    }

    func setAvatar(_ data: Data, displayName: String, bio: String) async throws -> OwnerProfile {
        guard !data.isEmpty, data.count <= 1_500_000 else { throw HouseholdError(L("That image could not be opened.")) }
        if household != nil {
            let reply = try await run("profile_avatar_set", ["display_name": displayName, "bio": bio,
                "mime_type": "image/jpeg"], arguments: [.bytes(data)])
            return OwnerProfile(reply["profile"]?.mapValue ?? [:])
        }
        var handle = ""
        let token = freshToken()
        do {
            var offset = 0
            while offset < data.count {
                let end = min(offset + 128 * 1024, data.count)
                let reply = try await run("profile_avatar_upload", ["upload_id": handle, "upload_token": token,
                    "offset": String(offset)], arguments: [.bytes(data.subdata(in: offset..<end))])
                guard let received = reply["upload_id"]?.stringValue, !received.isEmpty,
                      reply["next_offset"]?.intValue == Int64(end) else { throw HouseholdError(L("The node returned invalid upload progress.")) }
                handle = received
                offset = end
            }
            let reply = try await run("profile_avatar_upload", ["upload_id": handle, "finished": "true",
                "size": String(data.count), "mime_type": "image/jpeg", "display_name": displayName, "bio": bio])
            return OwnerProfile(reply["profile"]?.mapValue ?? [:])
        } catch {
            if !handle.isEmpty { _ = try? await run("profile_avatar_abort", ["upload_id": handle]) }
            throw error
        }
    }

    func setProfile(displayName: String, bio: String) async throws -> OwnerProfile {
        let record = try await run("profile_set", [
            "display_name": displayName, "bio": bio, "avatar_action": "keep",
        ])
        return OwnerProfile(record["profile"]?.mapValue ?? [:])
    }
}

/// 24 random bytes, base64url -- the same token shape the node validates for
/// shares, uploads and QR requests.
func freshToken() -> String {
    var bytes = Data(count: 24)
    _ = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 24, $0.baseAddress!) }
    return encodeBase64URL(bytes)
}

/// Identifies this device to a share's viewer counter. Stored, so the count is
/// distinct devices rather than distinct openings.
func viewerToken() -> String {
    let key = "lifedrive.share-viewer.v1"
    if let existing = UserDefaults.standard.string(forKey: key) { return existing }
    let created = freshToken()
    UserDefaults.standard.set(created, forKey: key)
    return created
}

func mediaType(for name: String) -> String {
    let known = [
        "arw": "image/x-sony-arw",
        "sr2": "image/x-sony-sr2",
        "srf": "image/x-sony-srf",
        "dng": "image/x-adobe-dng",
        "cr2": "image/x-canon-cr2",
        "cr3": "image/x-canon-cr3",
        "crw": "image/x-canon-crw",
        "nef": "image/x-nikon-nef",
        "nrw": "image/x-nikon-nrw",
        "raf": "image/x-fuji-raf",
        "orf": "image/x-olympus-orf",
        "rw2": "image/x-panasonic-rw2",
        "pef": "image/x-pentax-pef",
        "srw": "image/x-samsung-srw",
        "raw": "image/x-panasonic-raw",
        "rwl": "image/x-leica-rwl",
        "3fr": "image/x-hasselblad-3fr",
        "fff": "image/x-hasselblad-fff",
        "iiq": "image/x-phaseone-iiq",
        "x3f": "image/x-sigma-x3f",
        "mos": "image/x-leaf-mos",
        "kdc": "image/x-kodak-kdc",
        "dcr": "image/x-kodak-dcr",
        "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif",
        "webp": "image/webp", "heic": "image/heic", "mp4": "video/mp4", "mov": "video/quicktime",
        "avi": "video/x-msvideo", "wmv": "video/x-ms-wmv", "mpg": "video/mpeg", "mpeg": "video/mpeg", "vob": "video/mpeg",
        "flv": "video/x-flv", "m4v": "video/x-m4v", "webm": "video/webm", "mp3": "audio/mpeg", "m4a": "audio/mp4",
        "wav": "audio/wav", "flac": "audio/flac", "pdf": "application/pdf", "txt": "text/plain",
    ]
    return known[(name as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
}

func driveKind(for name: String) -> String {
    let ext = (name as NSString).pathExtension.lowercased()
    if ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff", "arw", "sr2", "srf", "dng", "cr2", "cr3", "crw", "nef", "nrw", "raf", "orf", "rw2", "pef", "srw", "raw", "rwl", "3fr", "fff", "iiq", "x3f", "mos", "kdc", "dcr"].contains(ext) { return "image" }
    if ["mp4", "mov", "m4v", "webm", "mkv", "avi", "wmv", "flv", "mpg", "mpeg", "vob"].contains(ext) { return "video" }
    if ["mp3", "m4a", "aac", "wav", "flac", "ogg", "opus"].contains(ext) { return "audio" }
    if ext == "pdf" { return "pdf" }
    return "file"
}

/// The catalog kept changing under a paged listing, as Android's ListingChangedException.
struct ListingChangedError: LocalizedError {
    var errorDescription: String? { L("Files are still changing. Pull to refresh again shortly.") }
}
