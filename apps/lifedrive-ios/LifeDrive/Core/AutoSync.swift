import CryptoKit
import Foundation
import Network
import Photos

struct SyncFolder: Codable, Identifiable {
    let id: UUID
    let name: String
    var bookmark: Data
}

private struct SyncReceipt: Codable {
    let revision: String
    let path: String
}

/// Change detection stays per path, while the digest tells identical content
/// apart from a changed file at the same path.
private struct WeChatFileState: Codable {
    let size: Int
    let modified: Date?
    let digest: String
    /// The stat fast path is a hint, not proof; each file is re-hashed after
    /// this long since its last content verification.
    let verified: Date
}

private struct SyncPreferences: Codable {
    var photos = false
    var files = false
    var wechat = false
    var wifiOnly = true
    var folders: [SyncFolder] = []
    var wechatFolder: SyncFolder?
    var receipts: [String: SyncReceipt] = [:]
    var wechatStats: [String: WeChatFileState] = [:]
    var wechatLastFullCheck: Date?
    var destination = "Phone sync \(UUID().uuidString.prefix(8))"
    var lastCompleted: Date?
    var sourceLastCompleted: [String: Date] = [:]

    init(destination: String = "Phone sync \(UUID().uuidString.prefix(8))") {
        self.destination = destination
    }

    // Synthesized Codable does not use property defaults for absent keys.
    // New source settings must decode as disabled without discarding existing
    // consent, receipts or the destination when an older record is opened.
    // An older build that re-saves this record drops fields it does not know;
    // WeChat consent then decodes as disabled again after another upgrade.
    private enum CodingKeys: String, CodingKey {
        case photos, files, wechat, wifiOnly, folders, wechatFolder
        case receipts, wechatStats, wechatLastFullCheck, destination
        case lastCompleted, sourceLastCompleted
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        photos = try values.decodeIfPresent(Bool.self, forKey: .photos) ?? false
        files = try values.decodeIfPresent(Bool.self, forKey: .files) ?? false
        wechat = try values.decodeIfPresent(Bool.self, forKey: .wechat) ?? false
        wifiOnly = try values.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? true
        folders = try values.decodeIfPresent([SyncFolder].self, forKey: .folders) ?? []
        wechatFolder = try values.decodeIfPresent(SyncFolder.self, forKey: .wechatFolder)
        receipts = try values.decodeIfPresent([String: SyncReceipt].self, forKey: .receipts) ?? [:]
        wechatStats = try values.decodeIfPresent([String: WeChatFileState].self, forKey: .wechatStats) ?? [:]
        wechatLastFullCheck = try values.decodeIfPresent(Date.self, forKey: .wechatLastFullCheck)
        destination = try values.decode(String.self, forKey: .destination)
        lastCompleted = try values.decodeIfPresent(Date.self, forKey: .lastCompleted)
        // The old global timestamp does not prove that each source completed.
        sourceLastCompleted = try values.decodeIfPresent([String: Date].self, forKey: .sourceLastCompleted) ?? [:]
    }

    func isEnabled(_ source: SyncSource) -> Bool {
        switch source {
        case .photos: return photos
        case .files: return files
        case .wechat: return wechat
        }
    }
}

/// Consent, bookmarks and receipts belong to this exact account, app and device.
/// Nothing is enabled by Photo Library permission alone.
@MainActor
final class AutoSync: ObservableObject {
    @Published private(set) var photosEnabled = false
    @Published private(set) var filesEnabled = false
    @Published private(set) var wechatEnabled = false
    @Published private(set) var wifiOnly = true
    @Published private(set) var folders: [SyncFolder] = []
    @Published private(set) var destination = ""
    @Published private(set) var hasLegacyCopies = false
    /// Each source owns a sibling beneath the shared per-device root.
    var photosDestination: String { sourceDestination(.photos) }
    var filesDestination: String { sourceDestination(.files) }
    var wechatDestination: String { sourceDestination(.wechat) }
    @Published private(set) var sourceStates: [SyncSource: SyncSourceState] = [:]
    @Published private(set) var status = "Auto sync is off."
    @Published private(set) var lastCompleted: Date?
    @Published private(set) var isRunning = false
    @Published private(set) var limitedPhotos = false
    @Published private(set) var deviceName = ""
    @Published private(set) var userName = ""
    @Published private(set) var scopeID = UUID()
    @Published var error: String?

    private var preferences = SyncPreferences()
    private var storageKey: String?
    private var client: DriveClient?
    private var worker: Task<Void, Never>?
    private var active = false
    private var networkAllowed = false
    private var onWiFi = false
    private var userWrites = 0
    private let monitor = NWPathMonitor()
    var didUpload: (() async -> Void)?

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi) && !path.isExpensive && !path.isConstrained
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = self.networkAllowed != available || self.onWiFi != wifi
                self.networkAllowed = available
                self.onWiFi = wifi
                if changed { self.restart() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "LifeDrive.auto-sync.network"))
    }

    func configure(identity: DeviceIdentity, client: DriveClient) async {
        let revision = UUID()
        scopeID = revision
        self.client = nil
        worker?.cancel()
        await worker?.value
        guard scopeID == revision else { return }
        let scope = [identity.nodeID, identity.appID, identity.uid, identity.cacheIdentity,
                     identity.household?.deviceID ?? "legacy"]
        let key = "lifedrive.auto-sync.v1." + syncDigest((try? JSONEncoder().encode(scope)) ?? Data())
        storageKey = key
        let stored = UserDefaults.standard.data(forKey: key)
        let decoded = stored.flatMap { try? JSONDecoder().decode(SyncPreferences.self, from: $0) }
        // Labels can change and are not identities. Existing roots stay put;
        // new roots derive from enrollment identity, independently of labels.
        preferences = decoded ?? SyncPreferences(destination: "Phone sync " + String(syncDigest(Data(key.utf8)).prefix(16)))
        sourceStates = [:]
        deviceName = identity.label
        let displayName = identity.household?.displayName ?? ""
        userName = displayName.isEmpty ? identity.uid : displayName
        error = stored != nil && decoded == nil ? "Saved sync settings could not be read. Auto sync is off; enable sources again to grant consent." : nil
        self.client = client
        save()
        restart()
    }

    func forget() async {
        scopeID = UUID()
        let revision = scopeID
        client = nil
        let forgottenKey = storageKey
        if let forgottenKey { UserDefaults.standard.removeObject(forKey: forgottenKey) }
        worker?.cancel()
        await worker?.value
        guard scopeID == revision else { return }
        storageKey = nil
        preferences = SyncPreferences()
        sourceStates = [:]
        error = nil
        deviceName = ""
        userName = ""
        publish()
        updateIdleStatus()
    }

    func setActive(_ value: Bool) {
        active = value
        restart()
    }

    func setPhotos(_ enabled: Bool) async {
        if enabled {
            let expectedKey = storageKey
            let expectedScope = scopeID
            guard expectedKey != nil else { return }
            let authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard storageKey == expectedKey, scopeID == expectedScope else { return }
            guard authorization == .authorized || authorization == .limited else {
                error = "Photo access is off. Allow access in iPhone Settings to enable photo sync."
                return
            }
            limitedPhotos = authorization == .limited
        }
        preferences.photos = enabled
        sourceStates[.photos] = SyncSourceState()
        save()
        restart()
    }

    func setFiles(_ enabled: Bool) {
        preferences.files = enabled
        sourceStates[.files] = SyncSourceState()
        save()
        restart()
    }

    func setWechat(_ enabled: Bool) {
        preferences.wechat = enabled
        sourceStates[.wechat] = SyncSourceState()
        save()
        restart()
    }

    func setWechatFolder(_ urls: [URL]) {
        guard storageKey != nil else { return }
        guard let url = urls.first else { return }
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                error = "Choose the WeChat folder shown in the Files app under On My iPhone."
                return
            }
            let bookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            let renewed = SyncFolder(id: UUID(), name: url.lastPathComponent, bookmark: bookmark)
            let oldPrefix = SyncSource.wechat.receiptPrefix
            if let previous = preferences.wechatFolder {
                var unusedStale = false
                let saved = try? URL(resolvingBookmarkData: previous.bookmark, options: [.withoutUI],
                                     relativeTo: nil, bookmarkDataIsStale: &unusedStale)
                if saved?.standardizedFileURL == url.standardizedFileURL {
                    // The same folder re-picked keeps its receipts under the new
                    // instance id; relative paths still match, so nothing re-hashes.
                    let newPrefix = SyncSource.wechat.receiptPrefix + "\(renewed.id.uuidString):"
                    let previousPrefix = oldPrefix + "\(previous.id.uuidString):"
                    var migrated: [String: SyncReceipt] = [:]
                    for (key, value) in preferences.receipts {
                        if key.hasPrefix(previousPrefix) {
                            migrated[newPrefix + key.dropFirst(previousPrefix.count)] = value
                        } else {
                            migrated[key] = value
                        }
                    }
                    preferences.receipts = migrated
                } else {
                    // A different folder drops old receipts; deterministic content
                    // names let the node's existing copies confirm each file again
                    // without re-uploading, but nothing is assumed about layout.
                    preferences.receipts = preferences.receipts.filter { !$0.key.hasPrefix(oldPrefix) }
                    preferences.wechatStats = [:]
                    preferences.wechatLastFullCheck = nil
                }
            }
            preferences.wechatFolder = renewed
            save()
            restart()
        } catch { self.error = "Could not save WeChat folder access: \(error.localizedDescription)" }
    }

    func removeWechatFolder() {
        guard let folder = preferences.wechatFolder else { return }
        let prefix = SyncSource.wechat.receiptPrefix + "\(folder.id.uuidString):"
        preferences.receipts = preferences.receipts.filter { !$0.key.hasPrefix(prefix) }
        preferences.wechatStats = [:]
        preferences.wechatLastFullCheck = nil
        preferences.wechatFolder = nil
        save()
        restart()
    }

    func setWiFiOnly(_ value: Bool) {
        preferences.wifiOnly = value
        save()
        restart()
    }

    func addFolders(_ urls: [URL]) {
        guard storageKey != nil else { return }
        do {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
                let duplicate = preferences.folders.contains { folder in
                    var stale = false
                    let saved = try? URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI],
                                         relativeTo: nil, bookmarkDataIsStale: &stale)
                    return saved?.standardizedFileURL == url.standardizedFileURL
                }
                if !duplicate {
                    let bookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                    preferences.folders.append(SyncFolder(id: UUID(), name: url.lastPathComponent, bookmark: bookmark))
                }
            }
        } catch { self.error = "Could not save folder access: \(error.localizedDescription)" }
        save()
        restart()
    }

    func removeFolder(_ id: UUID) {
        preferences.folders.removeAll { $0.id == id }
        preferences.receipts = preferences.receipts.filter { !$0.key.hasPrefix(SyncSource.files.receiptPrefix + "\(id):") }
        save()
        restart()
    }

    func syncNow() { restart() }

    func sourceDestination(_ source: SyncSource) -> String {
        source.destination(in: destination)
    }

    func sourceState(_ source: SyncSource) -> SyncSourceState {
        sourceStates[source] ?? SyncSourceState()
    }

    /// Drain auto sync before a user changes the drive tree.
    func beginUserWrite() async {
        userWrites += 1
        worker?.cancel()
        await worker?.value
    }

    func endUserWrite() {
        userWrites = max(0, userWrites - 1)
        restart()
    }

    private var canRun: Bool {
        active && client != nil && userWrites == 0 && networkAllowed &&
            (!preferences.wifiOnly || onWiFi) &&
            (preferences.photos || (preferences.files && !preferences.folders.isEmpty)
                || (preferences.wechat && preferences.wechatFolder != nil))
    }

    private func restart() {
        if let worker {
            worker.cancel()
            return // The old worker drains before a replacement starts.
        }
        updateIdleStatus()
        guard canRun, let client else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            // A force-quit can leave a staged original behind. No other sync
            // worker is alive here, so old staging directories are safe to clear.
            await SyncDisk.clearAbandonedSnapshots()
            while !Task.isCancelled && self.canRun {
                self.isRunning = true
                do {
                    try await self.syncPass(client)
                } catch is CancellationError {
                    break
                } catch {
                    if !Task.isCancelled {
                        self.status = "Sync paused: \(error.localizedDescription) Retrying in one minute."
                        for source in SyncSource.allCases where self.preferences.isEnabled(source) {
                            if source == .files && self.preferences.folders.isEmpty { continue }
                            if source == .wechat && self.preferences.wechatFolder == nil { continue }
                            self.sourceStates[source, default: SyncSourceState()].isRunning = false
                            self.sourceStates[source, default: SyncSourceState()].message = self.status
                        }
                    }
                }
                self.isRunning = false
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
            self.isRunning = false
            self.worker = nil
            self.restart()
        }
    }

    private func updateIdleStatus() {
        let wechatSelected = preferences.wechat && preferences.wechatFolder != nil
        if !preferences.photos && !preferences.files && !preferences.wechat { status = "Auto sync is off." }
        else if preferences.files && preferences.folders.isEmpty && !preferences.photos && !wechatSelected {
            status = "Choose a folder to sync."
        } else if preferences.wechat && preferences.wechatFolder == nil
            && !preferences.photos && !(preferences.files && !preferences.folders.isEmpty) {
            status = "Choose the WeChat folder to sync."
        } else if !active { status = "Sync resumes when LifeDrive is open." }
        else if userWrites > 0 { status = "Waiting for your file changes to finish." }
        else if !networkAllowed { status = "Waiting for a connection." }
        else if preferences.wifiOnly && !onWiFi { status = "Waiting for Wi-Fi without Low Data Mode." }
        else { status = "Checking for changes…" }
        for source in SyncSource.allCases {
            var state = sourceState(source)
            state.isRunning = false
            if !preferences.isEnabled(source) {
                state.message = state.failure ?? "Sync is off."
            } else if source == .files && preferences.folders.isEmpty {
                state.message = "Choose a folder to sync."
                state.failure = nil
            } else if source == .wechat && preferences.wechatFolder == nil {
                state.message = "Choose the WeChat folder to sync."
                state.failure = nil
            } else if !canRun {
                state.message = status
            } else {
                state.message = "Waiting to check for changes…"
            }
            sourceStates[source] = state
        }
    }

    private func save() {
        if let storageKey, let data = try? JSONEncoder().encode(preferences) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        publish()
    }

    private func publish() {
        photosEnabled = preferences.photos
        filesEnabled = preferences.files
        wechatEnabled = preferences.wechat
        wifiOnly = preferences.wifiOnly
        folders = preferences.folders
        destination = "/" + preferences.destination
        hasLegacyCopies = preferences.receipts.values.contains {
            $0.path.hasPrefix(destination + "/iOS/Photos/") || $0.path.hasPrefix(destination + "/iOS/Files/")
        }
        lastCompleted = preferences.lastCompleted
        for source in SyncSource.allCases {
            sourceStates[source, default: SyncSourceState()].lastCompleted = preferences.sourceLastCompleted[source.rawValue]
        }
        limitedPhotos = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
    }

    private struct SourcePassResult {
        var copied = 0
        var failures: [String] = []
        /// Replaces the generic "Up to date." when a source must qualify what
        /// its successful scan actually verified.
        var summary: String?
    }

    private func reportProgress(_ source: SyncSource, _ message: String) {
        sourceStates[source, default: SyncSourceState()].message = message
        status = "\(source.name): \(message)"
    }

    private func syncPass(_ client: DriveClient) async throws {
        try Task.checkCancellation()
        for source in SyncSource.allCases where preferences.isEnabled(source) {
            if source == .files && preferences.folders.isEmpty { continue }
            if source == .wechat && preferences.wechatFolder == nil { continue }
            sourceStates[source, default: SyncSourceState()].message = "Checking saved copies on the node…"
        }
        var remote = Dictionary(try await client.list(requireComplete: true).map { ($0.path, $0) }, uniquingKeysWith: { _, last in last })
        try Task.checkCancellation()
        var copied = 0
        var failures: [String] = []
        for source in SyncSource.allCases where preferences.isEnabled(source) {
            try Task.checkCancellation()
            // A source without authorized selections has not completed a scan.
            if source == .files && preferences.folders.isEmpty { continue }
            if source == .wechat && preferences.wechatFolder == nil { continue }
            sourceStates[source, default: SyncSourceState()].isRunning = true
            sourceStates[source, default: SyncSourceState()].failure = nil
            reportProgress(source, "Checking for changes…")
            let result: SourcePassResult
            do {
                switch source {
                case .photos: result = try await syncPhotos(client, remote: &remote)
                case .files: result = try await syncFiles(client, remote: &remote)
                case .wechat: result = try await syncWechat(client, remote: &remote)
                }
            } catch {
                try Task.checkCancellation()
                // Provider failures belong to this source. Other sources still run.
                sourceStates[source, default: SyncSourceState()].isRunning = false
                let message = error.localizedDescription
                sourceStates[source, default: SyncSourceState()].failure = message
                reportProgress(source, message + " Retrying in one minute.")
                failures.append("\(source.name): \(message)")
                continue
            }
            try Task.checkCancellation()
            copied += result.copied
            sourceStates[source, default: SyncSourceState()].isRunning = false
            if result.failures.isEmpty {
                preferences.sourceLastCompleted[source.rawValue] = Date()
                reportProgress(source, result.summary ?? "Up to date.")
            } else {
                let message = result.failures.joined(separator: "\n")
                sourceStates[source, default: SyncSourceState()].failure = message
                reportProgress(source, message + " Retrying in one minute.")
                failures.append("\(source.name): \(message)")
            }
            save()
        }
        try Task.checkCancellation()
        if failures.isEmpty {
            // An enabled source awaiting selection is not up to date.
            if preferences.files && preferences.folders.isEmpty {
                status = "Choose a folder to start Files sync."
            } else if preferences.wechat && preferences.wechatFolder == nil {
                status = "Choose the WeChat folder to start WeChat sync."
            } else {
                preferences.lastCompleted = Date()
                save()
                status = "Up to date. Checking again in one minute."
            }
        } else {
            status = failures.joined(separator: "\n") + " Retrying in one minute."
        }
        if copied > 0 { await didUpload?() }
    }

    private func syncPhotos(_ client: DriveClient, remote: inout [String: DriveObject]) async throws -> SourcePassResult {
        let photoRoot = sourceDestination(.photos)
        var copied = 0
        var failures: [String] = []
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        limitedPhotos = authorization == .limited
        if authorization != .authorized && authorization != .limited {
            preferences.photos = false
            save()
            failures.append("Photo access was removed. Enable photo sync again after allowing access.")
        } else {
            let assets = PHAsset.fetchAssets(with: nil)
            for index in 0..<assets.count {
                try Task.checkCancellation()
                let asset = assets.object(at: index)
                if asset.mediaType != .image && asset.mediaType != .video { continue }
                // Save originals, including the video component of Live Photos.
                let resources = PHAssetResource.assetResources(for: asset).filter {
                    [.photo, .video, .pairedVideo, .alternatePhoto].contains($0.type)
                }
                for (resourceIndex, resource) in resources.enumerated() {
                    try Task.checkCancellation()
                    let key = SyncSource.photos.receiptPrefix + "\(asset.localIdentifier):\(resource.type.rawValue):\(resourceIndex)"
                    let revision = "\((asset.modificationDate ?? asset.creationDate ?? .distantPast).timeIntervalSince1970)"
                    if let receipt = preferences.receipts[key], receipt.revision == revision,
                       remote[receipt.path]?.isFolder == false { continue }
                    reportProgress(.photos, "Checking photo \(index + 1) of \(assets.count)…")
                    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifedrive-sync-\(UUID())", isDirectory: true)
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        defer { try? FileManager.default.removeItem(at: directory) }
                        let original = directory.appendingPathComponent("source")
                        try await SyncPhotoExport.write(resource, to: original)
                        try Task.checkCancellation()
                        // Permission may have been revoked while iCloud was downloading.
                        guard PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).count > 0 else {
                            throw SyncFailure("Photo access changed. Check your photo selection.")
                        }
                        let digest = try await SyncDisk.digest(original)
                        let filename = syncFilename(resource.originalFilename, suffix: syncDigest(Data(key.utf8)).prefix(12) + "-" + digest)
                        let upload = directory.appendingPathComponent(filename)
                        try FileManager.default.moveItem(at: original, to: upload)
                        reportProgress(.photos, "Copying \(resource.originalFilename)…")
                        let path = try await send(upload, parent: photoRoot, client: client, remote: &remote)
                        try Task.checkCancellation()
                        preferences.receipts[key] = SyncReceipt(revision: revision, path: path)
                        save()
                        copied += 1
                    } catch {
                        try Task.checkCancellation()
                        failures.append("A photo could not sync: \(error.localizedDescription)")
                        break
                    }
                }
                // Stop this source on a refusal instead of hammering the node for every asset.
                if !failures.isEmpty { break }
            }
        }
        return SourcePassResult(copied: copied, failures: failures)
    }

    private func syncFiles(_ client: DriveClient, remote: inout [String: DriveObject]) async throws -> SourcePassResult {
        let fileRoot = sourceDestination(.files)
        var copied = 0
        var failures: [String] = []
        for folder in preferences.folders {
            try Task.checkCancellation()
            do {
                var stale = false
                let url = try URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                guard url.startAccessingSecurityScopedResource() else {
                    throw SyncFailure("Choose this folder again to restore access.")
                }
                defer { url.stopAccessingSecurityScopedResource() }
                if stale {
                    let renewed = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                    if let i = preferences.folders.firstIndex(where: { $0.id == folder.id }) {
                        preferences.folders[i].bookmark = renewed
                        save()
                    }
                }
                let files = try await SyncDisk.files(in: url)
                for file in files {
                    try Task.checkCancellation()
                    let relative = String(file.path.dropFirst(url.path.count + 1))
                    let key = SyncSource.files.receiptPrefix + "\(folder.id):\(relative)"
                    reportProgress(.files, "Checking \(folder.name): \(file.lastPathComponent)…")
                    let snapshot = try await SyncDisk.snapshot(file)
                    defer { try? FileManager.default.removeItem(at: snapshot.directory) }
                    try Task.checkCancellation()
                    if let receipt = preferences.receipts[key], receipt.revision == snapshot.digest,
                       remote[receipt.path]?.isFolder == false { continue }
                    let parent = (relative as NSString).deletingLastPathComponent
                    let source = syncFilename(folder.name, suffix: folder.id.uuidString)
                    let target = fileRoot + "/" + source + (parent.isEmpty ? "" : "/" + parent)
                    reportProgress(.files, "Copying \(folder.name): \(file.lastPathComponent)…")
                    let path = try await send(snapshot.file, parent: target, client: client, remote: &remote)
                    try Task.checkCancellation()
                    preferences.receipts[key] = SyncReceipt(revision: snapshot.digest, path: path)
                    save()
                    copied += 1
                }
            } catch {
                try Task.checkCancellation()
                failures.append("\(folder.name): \(error.localizedDescription)")
            }
        }
        return SourcePassResult(copied: copied, failures: failures)
    }

    /// Size and modification date are an optimization hint. Each file is
    /// hashed again within this window of its last content verification, so a
    /// same-size edit or a silent provider change cannot hide forever.
    private static let wechatReverifyInterval: TimeInterval = 7 * 24 * 60 * 60

    private func syncWechat(_ client: DriveClient, remote: inout [String: DriveObject]) async throws -> SourcePassResult {
        guard let folder = preferences.wechatFolder else {
            return SourcePassResult(copied: 0, failures: ["Choose the WeChat folder to sync."])
        }
        let wechatRoot = sourceDestination(.wechat)
        let prefix = SyncSource.wechat.receiptPrefix + "\(folder.id.uuidString):"
        // Receipts are per path so origins stay separate; this index maps a
        // digest to one confirmed node copy for reuse without re-transfer.
        var digestIndex: [String: String] = [:]
        for (key, receipt) in preferences.receipts where key.hasPrefix(prefix) {
            digestIndex[receipt.revision] = receipt.path
        }
        var copied = 0
        var failures: [String] = []
        var statSkips = 0
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            guard url.startAccessingSecurityScopedResource() else {
                throw SyncFailure("Choose the WeChat folder again to restore access.")
            }
            defer { url.stopAccessingSecurityScopedResource() }
            if stale {
                let renewed = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                if preferences.wechatFolder?.id == folder.id {
                    preferences.wechatFolder?.bookmark = renewed
                    save()
                }
            }
            let files = try await SyncDisk.files(in: url)
            for file in files {
                try Task.checkCancellation()
                let relative = String(file.path.dropFirst(url.path.count + 1))
                let stat = try await SyncDisk.stat(file)
                let key = prefix + relative
                // Fast path: unchanged size and date, content verified within
                // the re-verification window, and the node copy still present.
                if let known = preferences.wechatStats[relative],
                   let knownDate = known.modified, let fileDate = stat.modified,
                   knownDate == fileDate, known.size == stat.size,
                   Date().timeIntervalSince(known.verified) < Self.wechatReverifyInterval,
                   let receipt = preferences.receipts[key],
                   remote[receipt.path]?.isFolder == false {
                    statSkips += 1
                    continue
                }
                reportProgress(.wechat, "Checking \(file.lastPathComponent)…")
                let snapshot = try await SyncDisk.snapshot(file)
                defer { try? FileManager.default.removeItem(at: snapshot.directory) }
                try Task.checkCancellation()
                let remember: (String) -> Void = { path in
                    self.preferences.receipts[key] = SyncReceipt(revision: snapshot.digest, path: path)
                    self.preferences.wechatStats[relative] = WeChatFileState(
                        size: stat.size, modified: stat.modified,
                        digest: snapshot.digest, verified: Date())
                    self.save()
                }
                if let receipt = preferences.receipts[key], receipt.revision == snapshot.digest,
                   remote[receipt.path]?.isFolder == false {
                    remember(receipt.path) // Content verified again; nothing new.
                    continue
                }
                let parent = (relative as NSString).deletingLastPathComponent
                let target = wechatRoot + (parent.isEmpty ? "" : "/" + parent)
                let path = target + "/" + snapshot.file.lastPathComponent
                if let existing = remote[path], !existing.isFolder {
                    // A re-link back to a name used before: the deterministic
                    // content name already has its node copy.
                    remember(path)
                } else if let sourcePath = digestIndex[snapshot.digest],
                          remote[sourcePath]?.isFolder == false, sourcePath != path {
                    // Identical bytes at a new origin reuse the confirmed node
                    // copy server-side; the separate entry preserves the origin.
                    reportProgress(.wechat, "Copying \(file.lastPathComponent)…")
                    try await client.copy(sourcePath, to: target, named: snapshot.file.lastPathComponent)
                    remote[path] = DriveObject(.map([
                        "path": .string(path), "kind": .string("file"), "parent_path": .string(target)
                    ]))!
                    remember(path)
                    copied += 1
                } else {
                    reportProgress(.wechat, "Copying \(file.lastPathComponent)…")
                    let stored = try await send(snapshot.file, parent: target, client: client, remote: &remote)
                    try Task.checkCancellation()
                    digestIndex[snapshot.digest] = stored
                    remember(stored)
                    copied += 1
                }
            }
        } catch {
            try Task.checkCancellation()
            failures.append("WeChat: \(error.localizedDescription)")
        }
        if statSkips == 0, failures.isEmpty {
            preferences.wechatLastFullCheck = Date()
        }
        var summary: String?
        if failures.isEmpty, statSkips > 0 {
            if let fullCheck = preferences.wechatLastFullCheck {
                let age = Date().timeIntervalSince(fullCheck)
                let hours = Int(age / 3600)
                let described = hours < 1 ? "less than an hour" : (hours < 48 ? "\(hours) hours" : "\(hours / 24) days")
                summary = "No changes detected by size and date. Full content check \(described) ago."
            } else {
                summary = "No changes detected by size and date."
            }
        }
        return SourcePassResult(copied: copied, failures: failures, summary: summary)
    }

    private func send(_ file: URL, parent: String, client: DriveClient,
                      remote: inout [String: DriveObject]) async throws -> String {
        try Task.checkCancellation()
        var current = ""
        for part in parent.split(separator: "/") {
            let ancestor = current.isEmpty ? "/" : current
            current += "/" + part
            if let existing = remote[current] {
                guard existing.isFolder else { throw SyncFailure("A file is blocking the sync folder at \(current).") }
            } else {
                try Task.checkCancellation()
                guard let created = try await client.createFolder(named: String(part), in: ancestor), created.path == current else {
                    throw SyncFailure("The node did not confirm the sync folder.")
                }
                remote[current] = created
            }
        }
        let path = parent + "/" + file.lastPathComponent
        if let existing = remote[path] {
            guard !existing.isFolder else { throw SyncFailure("A folder is blocking \(file.lastPathComponent).") }
            return path // Deterministic content names recover a committed upload after a lost reply.
        }
        try Task.checkCancellation()
        guard let stored = try await client.upload(file, into: parent, kind: driveKind(for: file.lastPathComponent), progress: { _ in }),
              stored.path == path else { throw SyncFailure("The node did not confirm the uploaded file.") }
        remote[path] = stored
        return path
    }
}

private struct SyncFailure: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

private func syncDigest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func syncFilename(_ original: String, suffix: some StringProtocol) -> String {
    let leaf = (original as NSString).lastPathComponent
    let ext = String((leaf as NSString).pathExtension.prefix(16)).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    var stem = String((leaf as NSString).deletingPathExtension.prefix(48))
        .map { $0 == ":" || $0 == "\\" || $0.isNewline || $0.asciiValue == 0 ? "_" : String($0) }.joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
    while stem.utf8.count > 120 { stem.removeLast() }
    return (stem.isEmpty ? "File" : stem) + "--" + suffix + (ext.isEmpty ? "" : "." + ext)
}

/// Photos callbacks and task cancellation can race. The lock protects both the
/// continuation and file handle; cancellation closes the local copy immediately.
private final class SyncPhotoExport: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var requestID: PHAssetResourceDataRequestID?
    private var continuation: CheckedContinuation<Void, Error>?
    private var result: Result<Void, Error>?

    private init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw SyncFailure("There is not enough local storage to prepare this photo.")
        }
        handle = try FileHandle(forWritingTo: url)
    }

    static func write(_ resource: PHAssetResource, to url: URL) async throws {
        let export = try SyncPhotoExport(url: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                export.start(resource, continuation: continuation)
            }
        } onCancel: {
            export.finish(.failure(CancellationError()), cancelRequest: true)
        }
    }

    private func start(_ resource: PHAssetResource, continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
            return
        }
        self.continuation = continuation
        lock.unlock()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let id = PHAssetResourceManager.default().requestData(for: resource, options: options) { [self] data in
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            do {
                try handle.write(contentsOf: data)
                lock.unlock()
            } catch {
                lock.unlock()
                finish(.failure(error), cancelRequest: true)
            }
        } completionHandler: { [self] error in
            finish(error.map { .failure($0) } ?? .success(()), cancelRequest: false)
        }
        lock.lock()
        requestID = id
        let finished = result != nil
        lock.unlock()
        if finished { PHAssetResourceManager.default().cancelDataRequest(id) }
    }

    private func finish(_ result: Result<Void, Error>, cancelRequest: Bool) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        var final = result
        do { try handle.close() } catch { if case .success = final { final = .failure(error) } }
        self.result = final
        let continuation = self.continuation
        self.continuation = nil
        let id = requestID
        lock.unlock()
        if cancelRequest, let id { PHAssetResourceManager.default().cancelDataRequest(id) }
        continuation?.resume(with: final)
    }
}

/// Coordinate provider reads and hash bounded chunks away from the UI actor.
private actor SyncDisk {
    struct Snapshot: Sendable {
        let directory: URL
        let file: URL
        let digest: String
    }

    static func clearAbandonedSnapshots() async {
        _ = try? await run {
            let root = FileManager.default.temporaryDirectory
            for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let prefix = "lifedrive-sync-"
                if url.lastPathComponent.hasPrefix(prefix),
                   UUID(uuidString: String(url.lastPathComponent.dropFirst(prefix.count))) != nil {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    static func files(in root: URL) async throws -> [URL] {
        try await run {
            var failure: Error?
            guard let entries = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                    failure = error
                    return false
                }) else { throw SyncFailure("This folder could not be read. Choose it again.") }
            var files: [URL] = []
            for case let url as URL in entries {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isSymbolicLink == true { entries.skipDescendants(); continue }
                if values.isRegularFile == true { files.append(url) }
            }
            if let failure { throw failure }
            return files.sorted { $0.path < $1.path }
        }
    }

    static func digest(_ url: URL) async throws -> String { try await run { try hash(url) } }

    /// A nil modification date never matches, so undated provider files are
    /// hashed rather than skipped.
    struct FileStat: Sendable {
        let size: Int
        let modified: Date?
    }

    static func stat(_ url: URL) async throws -> FileStat {
        try await run {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return FileStat(size: values.fileSize ?? 0, modified: values.contentModificationDate)
        }
    }

    static func snapshot(_ url: URL) async throws -> Snapshot {
        try await run {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifedrive-sync-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            do {
                let copy = directory.appendingPathComponent("source")
                var coordinatorError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinatorError) { source in
                    do {
                        try Task.checkCancellation()
                        guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                            throw SyncFailure("Symbolic links are not synced.")
                        }
                        try FileManager.default.copyItem(at: source, to: copy)
                    } catch { copyError = error }
                }
                if let coordinatorError { throw coordinatorError }
                if let copyError { throw copyError }
                let digest = try hash(copy)
                let named = directory.appendingPathComponent(syncFilename(url.lastPathComponent, suffix: digest))
                try FileManager.default.moveItem(at: copy, to: named)
                return Snapshot(directory: directory, file: named, digest: digest)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
    }

    private static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility, operation: body)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
