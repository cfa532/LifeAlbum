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

private struct SyncPreferences: Codable {
    var contentGeneration: UInt64 = 0
    var resetPaused = false
    var separateStorage = false
    var photos = false
    var files = false
    var wifiOnly = true
    var folders: [SyncFolder] = []
    var receipts: [String: SyncReceipt] = [:]
    var destination = "Phone sync \(UUID().uuidString.prefix(8))"
    var lastCompleted: Date?
    var sourceLastCompleted: [String: Date] = [:]
    var sourceLatestBackedUp: [String: Date] = [:]
    // Interrupted transfers are keyed by source and target, in this enrollment's scope.
    // Target names include the full content digest, so changed content never
    // resumes into an older file's partially written bytes.
    var pendingUploads: [String: UploadCheckpoint] = [:]

    init(destination: String = "Phone sync \(UUID().uuidString.prefix(8))") {
        self.destination = destination
    }

    // Synthesized Codable does not use property defaults for absent keys.
    // New source settings must decode as disabled without discarding existing
    // consent, receipts or the destination when an older record is opened.
    // Retired source keys are ignored and disappear on the next save, while
    // Photos/Files consent, bookmarks and receipts keep their original scope.
    private enum CodingKeys: String, CodingKey {
        case contentGeneration, resetPaused
        case separateStorage, photos, files, wifiOnly, folders
        case receipts, destination
        case lastCompleted, sourceLastCompleted, sourceLatestBackedUp, pendingUploads
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        contentGeneration = try values.decodeIfPresent(UInt64.self, forKey: .contentGeneration) ?? 0
        resetPaused = try values.decodeIfPresent(Bool.self, forKey: .resetPaused) ?? false
        separateStorage = try values.decodeIfPresent(Bool.self, forKey: .separateStorage) ?? false
        photos = try values.decodeIfPresent(Bool.self, forKey: .photos) ?? false
        files = try values.decodeIfPresent(Bool.self, forKey: .files) ?? false
        wifiOnly = try values.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? true
        folders = try values.decodeIfPresent([SyncFolder].self, forKey: .folders) ?? []
        receipts = try values.decodeIfPresent([String: SyncReceipt].self, forKey: .receipts) ?? [:]
        destination = try values.decode(String.self, forKey: .destination)
        lastCompleted = try values.decodeIfPresent(Date.self, forKey: .lastCompleted)
        // The old global timestamp does not prove that each source completed.
        sourceLatestBackedUp = try values.decodeIfPresent([String: Date].self, forKey: .sourceLatestBackedUp) ?? [:]
        sourceLastCompleted = try values.decodeIfPresent([String: Date].self, forKey: .sourceLastCompleted) ?? [:]
        let saved = try values.decodeIfPresent([String: UploadCheckpoint].self, forKey: .pendingUploads) ?? [:]
        pendingUploads = [:]
        for (key, checkpoint) in saved {
            // Upgrade the older one-checkpoint-per-source format without losing a transfer.
            let source = key.split(separator: ":", maxSplits: 1).first.map(String.init) ?? key
            pendingUploads[source + ":" + checkpoint.targetPath] = checkpoint
        }
    }

    func isEnabled(_ source: SyncSource) -> Bool {
        switch source {
        case .photos: return photos
        case .files: return files
        }
    }
}

/// Consent, bookmarks and receipts belong to this exact account, app and device.
/// Nothing is enabled by Photo Library permission alone.
@MainActor
final class AutoSync: ObservableObject {
    @Published private(set) var photosEnabled = false
    @Published private(set) var filesEnabled = false
    @Published private(set) var wifiOnly = true
    @Published private(set) var folders: [SyncFolder] = []
    @Published private(set) var destination = ""
    /// Each source owns a sibling beneath the shared per-device root.
    var photosDestination: String { sourceDestination(.photos) }
    var filesDestination: String { sourceDestination(.files) }
    @Published private(set) var sourceStates: [SyncSource: SyncSourceState] = [:]
    @Published private(set) var status = L("Auto sync is off.")
    @Published private(set) var lastCompleted: Date?
    @Published private(set) var isRunning = false
    @Published private(set) var backgroundStatus = L("Tap Sync now to allow this backup to continue in the background.")
    @Published private(set) var limitedPhotos = false
    @Published private(set) var deviceName = ""
    /// The device folder last recorded on the node for this enrollment.
    private var reportedRoot = ""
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
    /// Set by Sync now and cleared when that pass finishes. A tap is an explicit
    /// request to back up on the current connection, so it lifts Wi-Fi only
    /// (and its Low Data Mode check) for that one pass; automatic checks keep
    /// the setting.
    private var userRequestedPass = false
    private var userWrites = 0
    private let background = BackupBackgroundExecution()
    private var backgroundStopped = false
    private struct ItemProgress {
        var start = 0.0
        var span = 0.0
        var fraction = 0.0
    }
    private struct SourceProgress {
        var total = 1
        var completed = 0
        var items: [Int: ItemProgress] = [:]
        var fraction: Double {
            (Double(completed) + items.values.reduce(0) { $0 + $1.fraction }) / Double(max(1, total))
        }
    }
    private var sourceProgress: [SyncSource: SourceProgress] = [:]
    private static let concurrentUploadsPerSource = 2

    /// Both source pipelines update one index on the main actor; no task holds
    /// an inout dictionary across a suspension or replaces another task's additions.
    @MainActor private final class RemoteIndex {
        var objects: [String: DriveObject]
        init(_ objects: [String: DriveObject]) { self.objects = objects }
        subscript(path: String) -> DriveObject? {
            get { objects[path] }
            set { objects[path] = newValue }
        }
    }
    private let monitor = NWPathMonitor()
    var didUpload: (() async -> Void)?
    /// Publish the committed tree and each confirmed addition immediately.
    /// A Photos pass can take hours or be cancelled before it finishes.
    var didReadBackups: (([DriveObject]) -> Void)?
    var didStoreBackup: ((DriveObject) -> Void)?

    init() {
        background.didStart = { [weak self] in
            guard let self else { return }
            self.backgroundStatus = L("Backup can continue when you lock the screen or switch apps.")
            if self.worker == nil { self.restart() }
        }
        background.didExpire = { [weak self] in
            guard let self else { return }
            // Expiration also means cancellation from the system progress UI.
            // Do not immediately resubmit or override that user action.
            self.backgroundStopped = true
            self.backgroundStatus = L("Background backup stopped. Progress is saved; tap Sync now to continue.")
            self.worker?.cancel()
            self.updateIdleStatus()
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi) && !path.isExpensive && !path.isConstrained
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = self.networkAllowed != available || self.onWiFi != wifi
                self.networkAllowed = available
                self.onWiFi = wifi
                // A path notification is not necessarily a lost connection.
                // Keep the current upload and its system progress when the new
                // path still satisfies the user's network preference.
                if changed && (self.worker == nil || !self.canRun) { self.restart() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "LifeDrive.auto-sync.network"))
    }

    func configure(identity: DeviceIdentity, client: DriveClient) async {
        background.finish(success: false)
        backgroundStopped = false
        backgroundStatus = L("Tap Sync now to allow this backup to continue in the background.")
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
        if let credential = identity.household, preferences.contentGeneration != ContentReset.generation(credential) {
            resetServerState(mode: ContentReset.mode(credential), generation: ContentReset.generation(credential))
        }
        if !preferences.separateStorage {
            preferences.receipts = [:]
            preferences.lastCompleted = nil
            preferences.sourceLastCompleted = [:]
            preferences.sourceLatestBackedUp = [:]
            preferences.separateStorage = true
        }
        sourceStates = [:]
        reportedRoot = ""
        deviceName = identity.label
        let displayName = identity.household?.displayName ?? ""
        userName = displayName.isEmpty ? identity.uid : displayName
        error = stored != nil && decoded == nil ? L("Saved sync settings could not be read. Auto sync is off; enable sources again to grant consent.") : nil
        self.client = client
        save()
        restart()
    }

    func forget() async {
        background.finish(success: false)
        backgroundStopped = false
        backgroundStatus = L("Tap Sync now to allow this backup to continue in the background.")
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
        guard active != value else { return }
        active = value
        // A foreground/background transition must not cancel a granted job.
        // Without a grant, retain the existing resumable suspension behavior.
        if worker == nil || !canRun { restart() }
    }

    func setPhotos(_ enabled: Bool) async {
        if enabled {
            let expectedKey = storageKey
            let expectedScope = scopeID
            guard expectedKey != nil else { return }
            let authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard storageKey == expectedKey, scopeID == expectedScope else { return }
            guard authorization == .authorized || authorization == .limited else {
                error = L("Photo access is off. Allow access in iPhone Settings to enable photo sync.")
                return
            }
            limitedPhotos = authorization == .limited
        }
        preferences.photos = enabled
        sourceStates[.photos] = SyncSourceState()
        save()
        if enabled { requestBackgroundBackup() }
        restart()
    }

    func setFiles(_ enabled: Bool) {
        preferences.files = enabled
        sourceStates[.files] = SyncSourceState()
        save()
        if enabled { requestBackgroundBackup() }
        restart()
    }

    func setWiFiOnly(_ value: Bool) {
        preferences.wifiOnly = value
        save()
        restart()
    }

    func addFolders(_ urls: [URL]) async {
        guard storageKey != nil else { return }
        let expectedScope = scopeID
        do {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let ownDrive = await FilesIntegration.owns(url)
                guard expectedScope == scopeID else { return }
                guard !ownDrive else {
                    error = L("Choose a folder outside LifeDrive. Syncing the node back into itself would create repeated copies.")
                    continue
                }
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
        } catch { self.error = L("Could not save folder access: {0}", error.localizedDescription) }
        save()
        if preferences.files { requestBackgroundBackup() }
        restart()
    }

    func removeFolder(_ id: UUID) {
        preferences.folders.removeAll { $0.id == id }
        preferences.receipts = preferences.receipts.filter { !$0.key.hasPrefix(SyncSource.files.receiptPrefix + "\(id):") }
        save()
        restart()
    }

    func resetServerState(mode: String, generation: UInt64) {
        scopeID = UUID()
        worker?.cancel()
        preferences.contentGeneration = generation
        preferences.resetPaused = mode == "empty"
        preferences.receipts = [:]; preferences.pendingUploads = [:]
        preferences.lastCompleted = nil; preferences.sourceLastCompleted = [:]; preferences.sourceLatestBackedUp = [:]
        sourceStates = [:]; reportedRoot = ""
        save()
    }

    func syncNow() {
        if preferences.resetPaused, let client {
            Task {
                do {
                    _ = try await client.householdCall("backups.resume")
                    preferences.resetPaused = false; save(); syncNow()
                } catch { self.error = L("Backups remain paused. Refresh the drive and try Sync now again.") }
            }
            return
        }
        userRequestedPass = true
        requestBackgroundBackup()
        restart()
    }

    func stopSync() {
        // Use the same resumable cancellation as the system's Stop action.
        // Keep automatic checks from restarting the worker as it drains.
        backgroundStopped = true
        userRequestedPass = false
        background.finish(success: false)
        backgroundStatus = L("Sync stopped. Progress is saved; tap Sync now to continue.")
        worker?.cancel()
        updateIdleStatus()
    }

    private func requestBackgroundBackup() {
        backgroundStopped = false
        guard active, client != nil, networkAllowed,
              preferences.photos || (preferences.files && !preferences.folders.isEmpty) else { return }
        backgroundStatus = background.request()
    }

    func localPhotoIdentifier(for object: DriveObject) -> String? {
        guard object.isBackup, preferences.photos else { return nil }
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else { return nil }
        let path = object.originalPath ?? object.path
        guard let key = preferences.receipts.first(where: {
            $0.value.path == path && $0.key.hasPrefix(SyncSource.photos.receiptPrefix)
        })?.key else { return nil }
        let parts = key.dropFirst(SyncSource.photos.receiptPrefix.count).split(separator: ":")
        guard parts.count >= 3 else { return nil }
        return parts.dropLast(2).joined(separator: ":")
    }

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
        !preferences.resetPaused && (active || background.isGranted) && !backgroundStopped && client != nil && userWrites == 0 && networkAllowed &&
            (!preferences.wifiOnly || onWiFi || userRequestedPass) &&
            (preferences.photos || (preferences.files && !preferences.folders.isEmpty))
    }

    private func restart() {
        if !preferences.photos && (!preferences.files || preferences.folders.isEmpty) {
            background.finish(success: false)
        }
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
                await ThumbnailStore.shared.setTransfersActive(true)
                do {
                    let success = try await self.syncPass(client)
                    if success { self.finishBackgroundPass(success: true) }
                } catch is CancellationError {
                    await ThumbnailStore.shared.setTransfersActive(false)
                    break
                } catch {
                    if !Task.isCancelled {
                        self.status = L("Progress saved. Waiting to continue.")
                        for source in SyncSource.allCases where self.preferences.isEnabled(source) {
                            if source == .files && self.preferences.folders.isEmpty { continue }
                            self.sourceStates[source, default: SyncSourceState()].isRunning = false
                            self.sourceStates[source, default: SyncSourceState()].message = self.status
                        }
                    }
                }
                if !Task.isCancelled { self.userRequestedPass = false }
                await ThumbnailStore.shared.setTransfersActive(false)
                self.isRunning = false
                if !self.active && !self.background.isGranted { break }
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
            self.isRunning = false
            self.worker = nil
            self.restart()
        }
    }

    private func updateIdleStatus() {
        if preferences.resetPaused { status = L("Drive reset. Tap Sync now to rebuild backups.") }
        else if !preferences.photos && !preferences.files { status = L("Auto sync is off.") }
        else if preferences.files && preferences.folders.isEmpty && !preferences.photos {
            status = L("Choose a folder to sync.")
        } else if backgroundStopped { status = backgroundStatus }
        else if !active && !background.isGranted {
            status = background.isRequested ? L("Waiting for iOS to start background backup.") : L("Backup paused. Open LifeDrive to resume the unfinished upload.")
        }
        else if userWrites > 0 { status = L("Waiting for your file changes to finish.") }
        else if !networkAllowed { status = L("Waiting for a connection.") }
        else if preferences.wifiOnly && !onWiFi && !userRequestedPass { status = L("Waiting for Wi-Fi without Low Data Mode.") }
        else { status = L("Checking for changes…") }
        for source in SyncSource.allCases {
            var state = sourceState(source)
            state.isRunning = false
            if !preferences.isEnabled(source) {
                state.message = L("Sync is off.")
            } else if source == .files && preferences.folders.isEmpty {
                state.message = L("Choose a folder to sync.")
                state.failure = nil
            } else if !canRun {
                state.message = status
            } else {
                state.message = L("Waiting to check for changes…")
            }
            sourceStates[source] = state
        }
    }

    private func save() {
        persistPreferences()
        publish()
    }

    private func persistPreferences() {
        if let storageKey, let data = try? JSONEncoder().encode(preferences) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private func publish() {
        photosEnabled = preferences.photos
        filesEnabled = preferences.files
        wifiOnly = preferences.wifiOnly
        folders = preferences.folders
        destination = "/" + preferences.destination
        lastCompleted = preferences.lastCompleted
        for source in SyncSource.allCases {
            sourceStates[source, default: SyncSourceState()].savedCopies = preferences.receipts.keys.filter { $0.hasPrefix(source.receiptPrefix) }.count
            sourceStates[source, default: SyncSourceState()].lastCompleted = preferences.sourceLastCompleted[source.rawValue]
            sourceStates[source, default: SyncSourceState()].latestBackedUpDate = preferences.sourceLatestBackedUp[source.rawValue]
        }
        limitedPhotos = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
    }

    private struct SourcePassResult: Sendable {
        var copied = 0
        var failures: [String] = []
    }

    private func reportProgress(_ source: SyncSource, _ message: String) {
        sourceStates[source, default: SyncSourceState()].message = message
        status = "\(source.name): \(message)"
        updateBackgroundProgress()
    }

    private func finishBackgroundPass(success: Bool) {
        guard background.isRequested else { return }
        background.finish(success: success)
        backgroundStatus = success ? L("This backup finished. Tap Sync now to start another background backup.")
                                   : L("Progress saved. Backup will continue when available.")
    }

    private func beginProgressItem(_ source: SyncSource, index: Int, count: Int,
                                   part: Int = 0, parts: Int = 1) {
        let span = 1.0 / Double(max(1, parts))
        let start = Double(part) * span
        sourceProgress[source, default: SourceProgress()].total = count
        sourceProgress[source, default: SourceProgress()].items[index] = ItemProgress(start: start, span: span, fraction: start)
    }

    private func finishProgressItem(_ source: SyncSource, index: Int) {
        let progress = sourceProgress[source]?.items[index] ?? ItemProgress()
        sourceProgress[source, default: SourceProgress()].items[index]?.fraction = progress.start + progress.span
        updateBackgroundProgress()
    }

    /// Keep a small rolling window busy, including local preparation. Stop
    /// admitting work on a failure, drain the other transfers, and advance the
    /// oldest-first date only past a contiguous run of confirmed items.
    private func syncConcurrently(_ source: SyncSource, count: Int, date: (Int) -> Date?,
                                  operation: @escaping @MainActor (Int) async throws -> SourcePassResult) async throws -> SourcePassResult {
        sourceProgress[source] = SourceProgress(total: count)
        return try await withThrowingTaskGroup(of: (Int, SourcePassResult).self) { group in
            var next = 0, frontier = 0
            var confirmed: Set<Int> = []
            var result = SourcePassResult()
            func enqueue(_ index: Int) {
                group.addTask { @MainActor in
                    try Task.checkCancellation()
                    return (index, try await operation(index))
                }
            }
            while next < min(count, Self.concurrentUploadsPerSource) { enqueue(next); next += 1 }
            while let (index, item) = try await group.next() {
                try Task.checkCancellation()
                result.copied += item.copied
                result.failures += item.failures
                if item.failures.isEmpty {
                    sourceProgress[source, default: SourceProgress()].items[index] = nil
                    sourceProgress[source, default: SourceProgress()].completed += 1
                    confirmed.insert(index)
                    var latest: Date?
                    while confirmed.remove(frontier) != nil {
                        if let confirmedDate = date(frontier) { latest = confirmedDate }
                        frontier += 1
                    }
                    recordBackedUp(source, date: latest)
                    updateBackgroundProgress()
                }
                if result.failures.isEmpty && next < count { enqueue(next); next += 1 }
            }
            return result
        }
    }

    private func updateBackgroundProgress() {
        let sources = SyncSource.allCases.filter { preferences.isEnabled($0) && ($0 != .files || !preferences.folders.isEmpty) }
        let fraction = sources.reduce(0.0) { $0 + (sourceProgress[$1]?.fraction ?? 0) } / Double(max(1, sources.count))
        background.update(fraction: fraction, message: status)
    }

    private func syncPass(_ client: DriveClient) async throws -> Bool {
        sourceProgress = [:]
        try Task.checkCancellation()
        for source in SyncSource.allCases where preferences.isEnabled(source) {
            if source == .files && preferences.folders.isEmpty { continue }
            sourceStates[source, default: SyncSourceState()].message = L("Checking saved copies on the node…")
        }
        let listed = try await client.list(requireComplete: true)
        guard await client.stagesBackupsOnNode else {
            throw SyncFailure(L("Update your LifeDrive node to enable upload-first backups."))
        }
        try Task.checkCancellation()
        didReadBackups?(listed)
        let remote = RemoteIndex(Dictionary(listed.map { ($0.path, $0) }, uniquingKeysWith: { _, last in last }))
        // Prepare the shared device root before either source writes below it.
        try await ensureBackupFolder(destination, client: client, remote: remote)
        // Tell the node which folder is this device's, so other devices can put
        // a name on it. A node without the operation leaves the folder unnamed;
        // that is no reason to stop a backup, and the next pass tries again.
        if reportedRoot != destination {
            do {
                _ = try await client.householdCall("devices.set_sync_root", ["path": destination])
                reportedRoot = destination
            } catch {}
        }
        var copied = 0
        var failures: [String] = []
        // Each source owns a bounded pipeline, so a large video cannot starve Files.
        try await withThrowingTaskGroup(of: (SyncSource, SourcePassResult).self) { group in
            for source in SyncSource.allCases where preferences.isEnabled(source) {
                if source == .files && preferences.folders.isEmpty { continue }
                group.addTask { @MainActor in
                    let result = try await self.syncSource(source, client: client, remote: remote)
                    return (source, result)
                }
            }
            for try await (source, result) in group {
                try Task.checkCancellation()
                copied += result.copied
                sourceStates[source, default: SyncSourceState()].isRunning = false
                if result.failures.isEmpty {
                    preferences.sourceLastCompleted[source.rawValue] = Date()
                    sourceProgress[source] = SourceProgress(total: 1, completed: 1)
                    reportProgress(source, L("Up to date."))
                } else {
                    let message = result.failures.joined(separator: "\n")
                    sourceStates[source, default: SyncSourceState()].failure = message
                    reportProgress(source, L("Progress saved. Waiting to continue."))
                    failures.append("\(source.name): \(message)")
                }
                save()
            }
        }
        try Task.checkCancellation()
        if failures.isEmpty {
            // An enabled source awaiting selection is not up to date.
            if preferences.files && preferences.folders.isEmpty {
                status = L("Choose a folder to start Files sync.")
            } else {
                preferences.lastCompleted = Date()
                save()
                status = L("Up to date. Checking again in one minute.")
            }
        } else {
            status = L("Progress saved. Waiting to continue.")
        }
        // Confirmed rows are already published individually. A broad refresh
        // must not spend the remaining background grant on unrelated metadata.
        if copied > 0 && active { await didUpload?() }
        return failures.isEmpty && !(preferences.files && preferences.folders.isEmpty)
    }

    private func syncSource(_ source: SyncSource, client: DriveClient,
                            remote: RemoteIndex) async throws -> SourcePassResult {
        try Task.checkCancellation()
        sourceStates[source, default: SyncSourceState()].isRunning = true
        sourceStates[source, default: SyncSourceState()].failure = nil
        // Keep the last confirmed source date visible across interruptions.
        reportProgress(source, L("Checking saved copies; completed files will be skipped…"))
        do {
            switch source {
            case .photos: return try await syncPhotos(client, remote: remote)
            case .files: return try await syncFiles(client, remote: remote)
            }
        } catch {
            try Task.checkCancellation()
            return SourcePassResult(failures: [error.localizedDescription])
        }
    }

    private func recordBackedUp(_ source: SyncSource, date: Date?) {
        guard let date else { return }
        if let latest = preferences.sourceLatestBackedUp[source.rawValue], latest >= date { return }
        preferences.sourceLatestBackedUp[source.rawValue] = date
        save()
    }

    private func syncPhotos(_ client: DriveClient, remote: RemoteIndex) async throws -> SourcePassResult {
        let photoRoot = sourceDestination(.photos)
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        limitedPhotos = authorization == .limited
        if authorization != .authorized && authorization != .limited {
            preferences.photos = false
            save()
            return SourcePassResult(failures: [L("Photo access was removed. Enable photo sync again after allowing access.")])
        } else {
            let fetched = PHAsset.fetchAssets(with: nil)
            // Photo age means when it was taken, not when an edit was made.
            let assets = (0..<fetched.count).map { fetched.object(at: $0) }.sorted {
                let left = $0.creationDate ?? $0.modificationDate ?? .distantPast
                let right = $1.creationDate ?? $1.modificationDate ?? .distantPast
                return left == right ? $0.localIdentifier < $1.localIdentifier : left < right
            }
            return try await syncConcurrently(.photos, count: assets.count, date: { index in
                let asset = assets[index]
                return asset.mediaType == .image || asset.mediaType == .video ? asset.creationDate ?? asset.modificationDate : nil
            }) { [self] index in
                let asset = assets[index]
                var copied = 0
                var failures: [String] = []
                try Task.checkCancellation()
                if asset.mediaType != .image && asset.mediaType != .video { return SourcePassResult() }
                // Save originals, including the video component of Live Photos.
                let resources = PHAssetResource.assetResources(for: asset).filter {
                    [.photo, .video, .pairedVideo, .alternatePhoto].contains($0.type)
                }
                for (resourceIndex, resource) in resources.enumerated() {
                    try Task.checkCancellation()
                    beginProgressItem(.photos, index: index, count: assets.count, part: resourceIndex, parts: resources.count)
                    let key = SyncSource.photos.receiptPrefix + "\(asset.localIdentifier):\(resource.type.rawValue):\(resourceIndex)"
                    let revision = "\((asset.modificationDate ?? asset.creationDate ?? .distantPast).timeIntervalSince1970)"
                    if let receipt = preferences.receipts[key], receipt.revision == revision,
                       remote[receipt.path]?.isFolder == false {
                        finishProgressItem(.photos, index: index)
                        continue
                    }
                    reportProgress(.photos, L("Preparing photo {0} of {1}. Downloading its original if needed…", index + 1, assets.count))
                    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifedrive-sync-\(UUID())", isDirectory: true)
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        defer { try? FileManager.default.removeItem(at: directory) }
                        let original = directory.appendingPathComponent("source")
                        let digest = try await SyncPhotoExport.write(resource, to: original)
                        try Task.checkCancellation()
                        // Permission may have been revoked while iCloud was downloading.
                        guard PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).count > 0 else {
                            throw SyncFailure(L("Photo access changed. Check your photo selection."))
                        }
                        let filename = syncFilename(resource.originalFilename, suffix: syncDigest(Data(key.utf8)).prefix(12) + "-" + digest)
                        let upload = directory.appendingPathComponent(filename)
                        try FileManager.default.moveItem(at: original, to: upload)
                        reportProgress(.photos, "Copying \(resource.originalFilename)…")
                        // Group by capture month. Already-receipted photos keep
                        // their earlier path rather than being uploaded again.
                        let path = try await send(upload, parent: photoRoot + datedFolder(asset.creationDate ?? asset.modificationDate), source: .photos,
                                                  displayName: resource.originalFilename, client: client, remote: remote, progressIndex: index)
                        try Task.checkCancellation()
                        preferences.receipts[key] = SyncReceipt(revision: revision, path: path)
                        save()
                        copied += 1
                        finishProgressItem(.photos, index: index)
                    } catch {
                        try Task.checkCancellation()
                        failures.append(L("A photo could not sync: {0}", error.localizedDescription))
                        break
                    }
                }
                // Only a fully confirmed asset can advance the oldest-first date.
                return SourcePassResult(copied: copied, failures: failures)
            }
        }
    }

    private func syncFiles(_ client: DriveClient, remote: RemoteIndex) async throws -> SourcePassResult {
        struct PendingFile {
            let folder: SyncFolder
            let root: URL
            let file: URL
            let date: Date?
        }
        let fileRoot = sourceDestination(.files)
        var opened: [URL] = []
        defer { for url in opened { url.stopAccessingSecurityScopedResource() } }
        var pending: [PendingFile] = []
        // Inventory every selected folder before copying, so dates determine
        // order across folders as well as within each folder.
        for folder in preferences.folders {
            try Task.checkCancellation()
            do {
                var stale = false
                let root = try URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI],
                                   relativeTo: nil, bookmarkDataIsStale: &stale)
                guard root.startAccessingSecurityScopedResource() else {
                    throw SyncFailure(L("Choose this folder again to restore access."))
                }
                opened.append(root)
                if stale {
                    let renewed = try root.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                    if let i = preferences.folders.firstIndex(where: { $0.id == folder.id }) {
                        preferences.folders[i].bookmark = renewed
                        save()
                    }
                }
                reportProgress(.files, L("Finding oldest files in {0}…", folder.name))
                for entry in try await SyncDisk.datedFiles(in: root) {
                    pending.append(PendingFile(folder: folder, root: root, file: entry.url, date: entry.date))
                }
            } catch {
                try Task.checkCancellation()
                // An unreadable folder may contain the oldest items. Do not
                // silently skip it and report progress through newer dates.
                return SourcePassResult(failures: ["\(folder.name): \(error.localizedDescription)"])
            }
        }
        pending.sort {
            let left = $0.date ?? .distantPast, right = $1.date ?? .distantPast
            if left != right { return left < right }
            if $0.folder.id != $1.folder.id { return $0.folder.id.uuidString < $1.folder.id.uuidString }
            return $0.file.path < $1.file.path
        }
        let entries = pending
        return try await syncConcurrently(.files, count: entries.count, date: { entries[$0].date }) { [self] index in
            let entry = entries[index]
            try Task.checkCancellation()
            beginProgressItem(.files, index: index, count: entries.count)
            let folder = entry.folder, file = entry.file
            do {
                let relative = String(file.path.dropFirst(entry.root.path.count + 1))
                let key = SyncSource.files.receiptPrefix + "\(folder.id):\(relative)"
                reportProgress(.files, "Checking \(folder.name): \(file.lastPathComponent)…")
                let snapshot = try await SyncDisk.snapshot(file)
                defer { try? FileManager.default.removeItem(at: snapshot.directory) }
                try Task.checkCancellation()
                guard snapshot.sourceDate == entry.date else {
                    throw SyncFailure(L("This file changed while preparing the backup. The next scan will check the oldest files again."))
                }
                if let receipt = preferences.receipts[key], receipt.revision == snapshot.digest,
                   remote[receipt.path]?.isFolder == false {
                    finishProgressItem(.files, index: index)
                    return SourcePassResult()
                }
                let parent = (relative as NSString).deletingLastPathComponent
                let source = syncFilename(folder.name, suffix: folder.id.uuidString)
                let target = fileRoot + "/" + source + (parent.isEmpty ? "" : "/" + parent)
                reportProgress(.files, "Copying \(folder.name): \(file.lastPathComponent)…")
                let path = try await send(snapshot.file, parent: target, source: .files,
                                          displayName: file.lastPathComponent, client: client, remote: remote, progressIndex: index)
                try Task.checkCancellation()
                preferences.receipts[key] = SyncReceipt(revision: snapshot.digest, path: path)
                save()
                finishProgressItem(.files, index: index)
                return SourcePassResult(copied: 1)
            } catch {
                try Task.checkCancellation()
                return SourcePassResult(failures: ["\(folder.name): \(error.localizedDescription)"])
            }
        }
    }

    /// "/YYYY/MM" in the phone's calendar for a capture date, or "" when unknown.
    private func datedFolder(_ date: Date?) -> String {
        guard let date else { return "" }
        let parts = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        guard let year = parts.year, let month = parts.month else { return "" }
        return String(format: "/%04d/%02d", year, month)
    }

    private func ensureBackupFolder(_ parent: String, client: DriveClient,
                                    remote: RemoteIndex) async throws {
        let deferCreation = await client.stagesBackupsOnNode
        var current = ""
        for part in parent.split(separator: "/") {
            let ancestor = current.isEmpty ? "/" : current
            current += "/" + part
            if let existing = remote[current] {
                guard existing.isFolder else { throw SyncFailure(L("A file is blocking the sync folder at {0}.", current)) }
            } else if !deferCreation {
                try Task.checkCancellation()
                guard let created = try await client.createFolder(named: String(part), in: ancestor), created.path == current else {
                    throw SyncFailure(L("The node did not confirm the sync folder."))
                }
                remote[current] = created
                didStoreBackup?(created)
            }
        }
    }

    private func send(_ file: URL, parent: String, source: SyncSource, displayName: String, client: DriveClient,
                      remote: RemoteIndex, progressIndex: Int) async throws -> String {
        try Task.checkCancellation()
        try await ensureBackupFolder(parent, client: client, remote: remote)
        let path = parent + "/" + file.lastPathComponent
        let checkpointKey = source.rawValue + ":" + path
        if var previewObject = DriveObject(.map([
            "path": .string(path), "display_name": .string(file.lastPathComponent),
            "parent_path": .string(parent), "kind": .string(driveKind(for: file.lastPathComponent)),
            "media_type": .string(mediaType(for: file.lastPathComponent)),
        ])) {
            previewObject.storageArea = "backups"
            await ThumbnailStore.shared.enqueueLocalPreview(for: previewObject, source: file)
        }
        if let existing = remote[path] {
            guard !existing.isFolder else { throw SyncFailure(L("A folder is blocking {0}.", file.lastPathComponent)) }
            if preferences.pendingUploads[checkpointKey] != nil {
                preferences.pendingUploads[checkpointKey] = nil
                persistPreferences()
            }
            return path // Deterministic content names recover a committed upload after a lost reply.
        }
        try Task.checkCancellation()
        let scope = scopeID
        reportProgress(source, L("{0} · Preparing upload", displayName))
        guard let stored = try await client.upload(file, into: parent, kind: driveKind(for: file.lastPathComponent),
            resuming: preferences.pendingUploads[checkpointKey],
            checkpoint: { [weak self] checkpoint in
                await self?.saveUploadCheckpoint(checkpoint, key: checkpointKey, scope: scope)
            }, confirmedProgress: { [weak self] bytes, total in
                await self?.reportUploadProgress(source, index: progressIndex, name: displayName, bytes: bytes, total: total, scope: scope)
            }, progress: { _ in }),
              stored.path == path else { throw SyncFailure(L("The node did not confirm the uploaded file.")) }
        // No preview decoding or folder commits between transfers. The node
        // receipt also establishes the logical parent folders for browsing.
        try Task.checkCancellation()
        for folder in stored.backupAncestorFolders where remote[folder.path] == nil {
            remote[folder.path] = folder
            didStoreBackup?(folder)
        }
        remote[path] = stored
        didStoreBackup?(stored)
        return path
    }

    private func saveUploadCheckpoint(_ checkpoint: UploadCheckpoint?, key: String, scope: UUID) {
        guard scopeID == scope else { return }
        preferences.pendingUploads[key] = checkpoint
        // A transport checkpoint does not change any visible saved-copy counts.
        persistPreferences()
    }

    private func reportUploadProgress(_ source: SyncSource, index: Int, name: String, bytes: Int64, total: Int64, scope: UUID) {
        guard scopeID == scope else { return }
        if bytes == total {
            reportProgress(source, L("Saving {0} on your node…", name))
        } else {
            let copied = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            let size = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            let percent = Int(Double(bytes) / Double(max(1, total)) * 100)
            reportProgress(source, L("Current file · {0}: {1}% ({2} of {3})", name, percent, copied, size))
        }
        // Reserve the end of the item's range for the durable node receipt.
        let progress = sourceProgress[source]?.items[index] ?? ItemProgress()
        sourceProgress[source, default: SourceProgress()].items[index]?.fraction = progress.start + progress.span * 0.95 * Double(bytes) / Double(max(1, total))
        updateBackgroundProgress()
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
    private var continuation: CheckedContinuation<String, Error>?
    private var result: Result<String, Error>?
    private var digest = SHA256()

    private init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw SyncFailure(L("There is not enough local storage to prepare this photo."))
        }
        handle = try FileHandle(forWritingTo: url)
    }

    static func write(_ resource: PHAssetResource, to url: URL) async throws -> String {
        let export = try SyncPhotoExport(url: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                export.start(resource, continuation: continuation)
            }
        } onCancel: {
            export.finish(.failure(CancellationError()), cancelRequest: true)
        }
    }

    private func start(_ resource: PHAssetResource, continuation: CheckedContinuation<String, Error>) {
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
                digest.update(data: data)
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
        // Hash while Photos streams the snapshot, avoiding another complete
        // disk read of a large video before its first upload byte can be sent.
        let hashed = final.map { digest.finalize().map { String(format: "%02x", $0) }.joined() }
        self.result = hashed
        let continuation = self.continuation
        self.continuation = nil
        let id = requestID
        lock.unlock()
        if cancelRequest, let id { PHAssetResourceManager.default().cancelDataRequest(id) }
        continuation?.resume(with: hashed)
    }
}

/// Coordinate provider reads and hash bounded chunks away from the UI actor.
private actor SyncDisk {
    struct Snapshot: Sendable {
        let directory: URL
        let file: URL
        let digest: String
        let sourceDate: Date?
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

    struct DatedFile: Sendable {
        let url: URL
        let date: Date?
    }

    static func datedFiles(in root: URL) async throws -> [DatedFile] {
        try await run {
            var failure: Error?
            guard let entries = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                    failure = error
                    return false
                }) else { throw SyncFailure(L("This folder could not be read. Choose it again.")) }
            var files: [DatedFile] = []
            for case let url as URL in entries {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey])
                if values.isSymbolicLink == true { entries.skipDescendants(); continue }
                if values.isRegularFile == true {
                    files.append(DatedFile(url: url, date: values.contentModificationDate ?? values.creationDate))
                }
            }
            if let failure { throw failure }
            return files
        }
    }

    static func digest(_ url: URL) async throws -> String { try await run { try hash(url) } }

    static func snapshot(_ url: URL) async throws -> Snapshot {
        try await run {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lifedrive-sync-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            do {
                let copy = directory.appendingPathComponent("source")
                var coordinatorError: NSError?
                var copyError: Error?
                var sourceDate: Date?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinatorError) { source in
                    do {
                        try Task.checkCancellation()
                        let metadata = try source.resourceValues(forKeys: [.isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey])
                        guard metadata.isSymbolicLink != true else {
                            throw SyncFailure(L("Symbolic links are not synced."))
                        }
                        sourceDate = metadata.contentModificationDate ?? metadata.creationDate
                        try FileManager.default.copyItem(at: source, to: copy)
                    } catch { copyError = error }
                }
                if let coordinatorError { throw coordinatorError }
                if let copyError { throw copyError }
                let digest = try hash(copy)
                let named = directory.appendingPathComponent(syncFilename(url.lastPathComponent, suffix: digest))
                try FileManager.default.moveItem(at: copy, to: named)
                return Snapshot(directory: directory, file: named, digest: digest, sourceDate: sourceDate)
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
