import CryptoKit
import Foundation
import Network
import Photos
import UserNotifications

struct SyncFolder: Codable, Identifiable {
    let id: UUID
    let name: String
    var bookmark: Data
}

private struct SyncReceipt: Codable {
    let revision: String
    let path: String
    /// A cheap provider-reported identity for Files sources. Older receipts
    /// decode without one and are hashed once before being upgraded.
    let sourceFingerprint: String?

    init(revision: String, path: String, sourceFingerprint: String? = nil) {
        self.revision = revision
        self.path = path
        self.sourceFingerprint = sourceFingerprint
    }
}

private struct SyncPreferences: Codable {
    var contentGeneration: UInt64 = 0
    var resetPaused = false
    var separateStorage = false
    var photos = false
    var files = false
    var wifiOnly = true
    var userPaused = false
    var reminderDays = 0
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
        case separateStorage, photos, files, wifiOnly, folders, userPaused, reminderDays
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
        userPaused = try values.decodeIfPresent(Bool.self, forKey: .userPaused) ?? false
        reminderDays = try values.decodeIfPresent(Int.self, forKey: .reminderDays) ?? 0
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
    @Published private(set) var reminderDays = 0
    @Published private(set) var automaticBackupStatus = L("iOS schedules automatic checks when background activity is available.")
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

    private let photoBackup = PhotoBackupController()
    private var photoCredential: HouseholdCredential?
    @Published private(set) var photoChangeStatus = L("Photo-change backup is off.")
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
    private let background = ContinuedTransferExecution()
    private var backgroundStopped = false
    private var pauseUntil: Date?
    private var pauseResumeTask: Task<Void, Never>?
    private var scheduledCompletion: ((Bool) -> Void)?
    private let reminders = BackupReminders()
    private var photoObserver: BackupPhotoObserver?
    private var configuredTransfers = false
    private var transferChanges: Task<Void, Never>?
    private var transferChangeRevision = 0
    var reminderScope: String? { storageKey }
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
    private static let idleForegroundPollInterval = 15 * 60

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
    /// Publish each confirmed addition without refreshing the whole tree.
    var didStoreBackup: ((DriveObject) -> Void)?
    /// A local browsing hint; the worker must never await a listing refresh.
    var didCheckPhotoBackups: (() -> Void)?

    var lastSavedPhotoBackup: String? {
        photoBackup.lastSavedBackup(scope: storageKey, generation: preferences.contentGeneration)
    }

    init() {
        photoBackup.statusChanged = { [weak self] in self?.photoChangeStatus = $0 }
        photoBackup.initialReceipts = { [weak self] in
            (self?.preferences.receipts ?? [:]).filter { $0.key.hasPrefix(SyncSource.photos.receiptPrefix) }
                .mapValues { PhotoBackupReceipt(revision: $0.revision, path: $0.path) }
        }
        background.didStart = { [weak self] in
            guard let self else { return }
            self.backgroundStatus = L("Backup can continue when you lock the screen or switch apps.")
            if !self.isRunning { self.restart() }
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
        photoObserver = BackupPhotoObserver { [weak self] in
            guard let self, self.photosEnabled else { return }
            let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if access != .authorized && access != .limited {
                Task { await self.setPhotos(false) }
                return
            }
            // PhotoKit observers notify an executing process. They do not wake
            // a terminated app; the Photos upload extension covers that case.
            if !self.isRunning { self.restart() }
        }
    }

    func configure(identity: DeviceIdentity, client: DriveClient) async {
        cancelScheduledBackup()
        configuredTransfers = false
        background.finish(success: false)
        backgroundStopped = false
        backgroundStatus = L("Tap Sync now to allow this backup to continue in the background.")
        let revision = UUID()
        scopeID = revision
        self.client = nil
        worker?.cancel()
        await worker?.value
        await transferChanges?.value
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
        // A user pause lasts only in this app session, never across a restart.
        pauseResumeTask?.cancel()
        pauseResumeTask = nil
        pauseUntil = nil
        preferences.userPaused = false
        backgroundStopped = false
        if let credential = identity.household, preferences.contentGeneration != ContentReset.generation(credential) {
            resetServerState(mode: ContentReset.mode(credential), generation: ContentReset.generation(credential))
        }
        let restoredScope = scopeID
        await transferChanges?.value
        guard scopeID == restoredScope, storageKey == key else { return }
        configuredTransfers = false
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
        photoCredential = identity.household
        mergePhotoReceipts()
        let enabled = enabledTransferSources
        let transferScope = scopeID
        await BackupUploadTransport.shared.reconcile(activeScope: key, enabledSources: enabled)
        guard scopeID == transferScope, storageKey == key else { return }
        configuredTransfers = true
        save()
        restart()
    }

    func forget() async {
        pauseResumeTask?.cancel()
        pauseResumeTask = nil
        pauseUntil = nil
        photoBackup.configure(scope: nil, credential: nil, generation: 0, root: "", enabled: false, wifiOnly: true)
        photoCredential = nil
        cancelScheduledBackup()
        configuredTransfers = false
        BackgroundBackupScheduler.shared.setEnabled(false)
        reminders.configure(scope: nil, days: 0, checkedAt: nil, enabled: false)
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
        if let forgottenKey { await BackupUploadTransport.shared.cancel(scope: forgottenKey) }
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
        resumeExpiredPause()
        if value && !preferences.userPaused { backgroundStopped = false }
        if value { mergePhotoReceipts() }
        refreshBackgroundServices()
        if value { BackgroundBackupScheduler.shared.requestSoon() }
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
        if !enabled { invalidateTransfers(source: SyncSource.photos.rawValue) }
        sourceStates[.photos] = SyncSourceState()
        save()
        if enabled { requestBackgroundBackup() }
        restart()
    }

    func setFiles(_ enabled: Bool) {
        preferences.files = enabled
        if !enabled { invalidateTransfers(source: SyncSource.files.rawValue) }
        sourceStates[.files] = SyncSourceState()
        save()
        if enabled { requestBackgroundBackup() }
        restart()
    }

    func setWiFiOnly(_ value: Bool) {
        preferences.wifiOnly = value
        if value { invalidateTransfers() }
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
        invalidateTransfers(source: SyncSource.files.rawValue)
        preferences.receipts = preferences.receipts.filter { !$0.key.hasPrefix(SyncSource.files.receiptPrefix + "\(id):") }
        save()
        restart()
    }

    func resetServerState(mode: String, generation: UInt64) {
        cancelScheduledBackup()
        scopeID = UUID()
        invalidateTransfers()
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
        preferences.userPaused = true
        pauseUntil = Date().addingTimeInterval(30 * 60)
        pauseResumeTask?.cancel()
        let expectedScope = scopeID
        pauseResumeTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000) }
            catch { return }
            guard let self, self.scopeID == expectedScope else { return }
            self.resumeExpiredPause()
            self.restart()
        }
        cancelScheduledBackup()
        invalidateTransfers()
        userRequestedPass = false
        background.finish(success: false)
        backgroundStatus = L("Sync paused for 30 minutes or until the app restarts.")
        worker?.cancel()
        save()
        updateIdleStatus()
    }

    private func resumeExpiredPause() {
        guard preferences.userPaused, let pauseUntil, Date() >= pauseUntil else { return }
        requestBackgroundBackup()
    }

    private func requestBackgroundBackup() {
        pauseResumeTask?.cancel()
        pauseResumeTask = nil
        pauseUntil = nil
        backgroundStopped = false
        preferences.userPaused = false
        save()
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
        if let scope = storageKey {
            await BackupUploadTransport.shared.cancel(scope: scope)
            try? await BackupUploadTransport.shared.drain(scope: scope)
        }
    }

    func endUserWrite() {
        userWrites = max(0, userWrites - 1)
        restart()
    }

    private var enabledTransferSources: Set<String> {
        guard !preferences.userPaused, !preferences.resetPaused else { return [] }
        return Set(SyncSource.allCases.filter { preferences.isEnabled($0) && ($0 != .files || !preferences.folders.isEmpty) }.map(\.rawValue))
    }

    /// Drain the producer before cancelling its durable writes. Keeping the
    /// producer gated also makes a quick off/on toggle safe: old cancellation
    /// cannot race and cancel a newly granted transfer.
    private func invalidateTransfers(source: String? = nil) {
        guard let scope = storageKey else { return }
        configuredTransfers = false
        transferChangeRevision += 1
        let change = transferChangeRevision
        let revision = scopeID
        let producer = worker
        producer?.cancel()
        let previous = transferChanges
        transferChanges = Task {
            await previous?.value
            await producer?.value
            await BackupUploadTransport.shared.cancel(scope: scope, source: source)
            guard storageKey == scope, scopeID == revision, transferChangeRevision == change else { return }
            configuredTransfers = true
            restart()
        }
    }

    private func transferPolicy(_ source: SyncSource) -> BackupTransferPolicy? {
        guard let scope = storageKey else { return nil }
        return BackupTransferPolicy(scope: scope, source: source.rawValue, wifiOnly: preferences.wifiOnly && !userRequestedPass)
    }

    private func mergePhotoReceipts() {
        for (key, receipt) in photoBackup.receipts(scope: storageKey, generation: preferences.contentGeneration) {
            if let saved = preferences.receipts[key], (Double(saved.revision) ?? 0) > (Double(receipt.revision) ?? 0) { continue }
            preferences.receipts[key] = SyncReceipt(revision: receipt.revision, path: receipt.path)
        }
        persistPreferences()
        publish()
        didCheckPhotoBackups?()
    }

    private func refreshBackgroundServices() {
        let photoEnabled = client != nil && preferences.photos && !preferences.userPaused && !preferences.resetPaused
        // An idle background launch must not reconnect/re-enable PhotoKit's
        // separate service. Its persisted consent already survives suspension.
        // Foreground entry refreshes configuration; revocation remains immediate.
        if active || !photoEnabled {
            photoBackup.configure(scope: storageKey, credential: photoCredential, generation: preferences.contentGeneration,
                                  root: destination, enabled: photoEnabled, wifiOnly: preferences.wifiOnly)
        }
        let enabled = client != nil && !enabledTransferSources.isEmpty
        let pausedSources = client != nil && !preferences.resetPaused && preferences.userPaused && pauseUntil != nil &&
            (preferences.photos || (preferences.files && !preferences.folders.isEmpty))
        BackgroundBackupScheduler.shared.setEnabled(enabled || pausedSources)
        if pausedSources, let pauseUntil { BackgroundBackupScheduler.shared.resumeAfterPause(at: pauseUntil) }
        reminders.configure(scope: storageKey, days: preferences.reminderDays,
                            checkedAt: preferences.lastCompleted, enabled: enabled)
        photoObserver?.setEnabled(enabled && preferences.photos)
    }

    func setReminderDays(_ days: Int) async {
        guard [0, 1, 3, 7].contains(days), storageKey != nil else { return }
        let scope = scopeID
        if days != 0 {
            do {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                guard scopeID == scope else { return }
                guard allowed else {
                    error = L("Allow notifications in iPhone Settings to receive backup reminders.")
                    return
                }
            } catch {
                guard scopeID == scope else { return }
                self.error = L("Backup reminders could not be enabled. Try again in iPhone Settings.")
                return
            }
        }
        preferences.reminderDays = days
        save()
    }

    func backgroundSchedulingUnavailable() {
        automaticBackupStatus = L("Automatic checks are unavailable. Open LifeDrive to continue your backup.")
    }

    func backgroundSchedulingAvailable() {
        automaticBackupStatus = L("iOS schedules automatic checks when background activity is available.")
    }

    func reminderSchedulingFailed() {
        error = L("The backup reminder could not be scheduled. Turn reminders off and on to try again.")
    }

    func beginScheduledBackup(completion: @escaping (Bool) -> Void) {
        resumeExpiredPause()
        guard scheduledCompletion == nil else { completion(false); return }
        if !preferences.userPaused { backgroundStopped = false }
        scheduledCompletion = completion
        guard canRun else { finishScheduledBackup(success: false); return }
        if !isRunning { restart() }
    }

    private func finishScheduledBackup(success: Bool) {
        let completion = scheduledCompletion
        scheduledCompletion = nil
        completion?(success)
    }

    func cancelScheduledBackup() {
        finishScheduledBackup(success: false)
        if !active && !background.isGranted { worker?.cancel() }
    }

    private var canRun: Bool {
        configuredTransfers && !preferences.resetPaused && !preferences.userPaused && (active || background.isGranted || scheduledCompletion != nil) && !backgroundStopped && client != nil && userWrites == 0 && networkAllowed &&
            (!preferences.wifiOnly || onWiFi || userRequestedPass) &&
            (preferences.photos || (preferences.files && !preferences.folders.isEmpty))
    }

    private func restart() {
        resumeExpiredPause()
        if !preferences.photos && (!preferences.files || preferences.folders.isEmpty) {
            background.finish(success: false)
            finishScheduledBackup(success: false)
        }
        if let worker {
            worker.cancel()
            return // The old worker drains before a replacement starts.
        }
        updateIdleStatus()
        guard canRun, let client else {
            // Losing the allowed network or pausing the producer must also
            // release its continued-processing grant. No worker remains to
            // finish that grant later, and waiting for iOS expiry wastes power.
            // Keep a queued request: it may still supply permission to resume.
            if background.isGranted { finishBackgroundPass(success: false) }
            finishScheduledBackup(success: false)
            return
        }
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
                    // A continued-processing grant covers one finite pass. A
                    // partial failure keeps its checkpoints, but must release
                    // the grant instead of rescanning the library every minute
                    // for as long as iOS leaves the task running.
                    self.finishBackgroundPass(success: success)
                    self.finishScheduledBackup(success: success)
                } catch is CancellationError {
                    await ThumbnailStore.shared.setTransfersActive(false)
                    break
                } catch {
                    // Transport and listing failures are also a completed
                    // attempt. The scheduled worker supplies the later retry.
                    self.finishBackgroundPass(success: false)
                    self.finishScheduledBackup(success: false)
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
                if !self.active && !self.background.isGranted && self.scheduledCompletion == nil { break }
                // A background grant or scheduled check already exits this loop
                // after one pass (see finishBackgroundPass/finishScheduledBackup
                // above), so only the foreground case repeats here. Photo
                // changes already restart the worker immediately through
                // BackupPhotoObserver; this interval only covers Files sources,
                // which have no change observer, and remote changes made by
                // other devices. Eventual delivery is acceptable, so this stays
                // long to avoid re-listing the remote and re-enumerating the
                // whole library every minute while the app sits open.
                do { try await Task.sleep(for: .seconds(Self.idleForegroundPollInterval)) } catch { break }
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
        else if !active && !background.isGranted && scheduledCompletion == nil {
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
        refreshBackgroundServices()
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
        reminderDays = preferences.reminderDays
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
        // Normal checks, including Sync now, consume the durable change queue.
        // They never enumerate the node to discover local changes.
        if try await sourcesUnchanged() {
            try Task.checkCancellation()
            let checkedAt = Date()
            for source in SyncSource.allCases where preferences.isEnabled(source) {
                preferences.sourceLastCompleted[source.rawValue] = checkedAt
                sourceStates[source, default: SyncSourceState()].isRunning = false
                sourceStates[source, default: SyncSourceState()].failure = nil
                sourceProgress[source] = SourceProgress(total: 1, completed: 1)
                reportProgress(source, L("Up to date."))
            }
            preferences.lastCompleted = checkedAt
            save()
            status = L("Up to date. Checking again in a bit.")
            return true
        }
        BackgroundBackupScheduler.shared.backupWorkDetected()
        if let scope = storageKey { try await BackupUploadTransport.shared.drain(scope: scope) }
        try Task.checkCancellation()
        try await client.prepareBackupUploads()
        try Task.checkCancellation()
        let remote = RemoteIndex([:])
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
                status = L("Up to date. Checking again in a bit.")
            }
        } else {
            status = L("Progress saved. Waiting to continue.")
        }
        // Individual receipts already update the backup browser. No full tree
        // refresh is needed after an incremental batch.
        return failures.isEmpty && !(preferences.files && preferences.folders.isEmpty)
    }

    /// Metadata only: never export originals, hash files, or contact the node
    /// just to discover that a previously completed background backup is idle.
    private func sourcesUnchanged() async throws -> Bool {
        guard preferences.pendingUploads.isEmpty else { return false }
        mergePhotoReceipts()
        if preferences.photos {
            let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard access == .authorized || access == .limited else { return false }
            guard let scope = storageKey else { return false }
            let batch = try await PhotoChangeIndex.refresh(scope: scope, generation: preferences.contentGeneration)
            if !batch.pending.isEmpty { return false }
        }
        if preferences.files {
            guard !preferences.folders.isEmpty else { return false }
            for folder in preferences.folders {
                try Task.checkCancellation()
                var stale = false
                let root = try URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI],
                                   relativeTo: nil, bookmarkDataIsStale: &stale)
                guard root.startAccessingSecurityScopedResource() else {
                    throw SyncFailure(L("Choose this folder again to restore access."))
                }
                defer { root.stopAccessingSecurityScopedResource() }
                if stale { return false }
                for entry in try await SyncDisk.datedFiles(in: root) {
                    try Task.checkCancellation()
                    let relative = String(entry.url.path.dropFirst(root.path.count + 1))
                    let key = SyncSource.files.receiptPrefix + "\(folder.id):\(relative)"
                    guard let fingerprint = entry.fingerprint,
                          preferences.receipts[key]?.sourceFingerprint == fingerprint else { return false }
                }
            }
        }
        return true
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
            case .photos:
                return try await BackupTransferContext.$policy.withValue(transferPolicy(source)) {
                    try await syncPhotos(client, remote: remote)
                }
            case .files:
                return try await BackupTransferContext.$policy.withValue(transferPolicy(source)) {
                    try await syncFiles(client, remote: remote)
                }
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
        mergePhotoReceipts()
        let photoRoot = sourceDestination(.photos)
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        limitedPhotos = authorization == .limited
        if authorization != .authorized && authorization != .limited {
            preferences.photos = false
            save()
            return SourcePassResult(failures: [L("Photo access was removed. Enable photo sync again after allowing access.")])
        } else {
            guard let scope = storageKey else { throw CancellationError() }
            let batch = try await PhotoChangeIndex.refresh(scope: scope, generation: preferences.contentGeneration)
            guard !batch.pending.isEmpty else { return SourcePassResult() }
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: Array(batch.pending.keys), options: nil)
            // Missing assets were deleted or removed from the allowed selection.
            // Remove local work only; this never deletes a saved node backup.
            var completed = batch.pending
            for index in 0..<fetched.count { completed[fetched.object(at: index).localIdentifier] = nil }
            defer { try? PhotoChangeIndex.acknowledge(completed, in: batch) }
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
                if asset.mediaType != .image && asset.mediaType != .video {
                    completed[asset.localIdentifier] = batch.pending[asset.localIdentifier]
                    return SourcePassResult()
                }
                // Save originals, including the video component of Live Photos.
                let resources = PHAssetResource.assetResources(for: asset).filter {
                    [.photo, .video, .pairedVideo, .alternatePhoto].contains($0.type)
                }
                for (resourceIndex, resource) in resources.enumerated() {
                    try Task.checkCancellation()
                    beginProgressItem(.photos, index: index, count: assets.count, part: resourceIndex, parts: resources.count)
                    let key = SyncSource.photos.receiptPrefix + "\(asset.localIdentifier):\(resource.type.rawValue):\(resourceIndex)"
                    let revision = "\((asset.modificationDate ?? asset.creationDate ?? .distantPast).timeIntervalSince1970)"
                    if let receipt = preferences.receipts[key], receipt.revision == revision {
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
                        photoBackup.record(key: key, receipt: PhotoBackupReceipt(revision: revision, path: path),
                                           scope: storageKey, generation: preferences.contentGeneration)
                        save()
                        copied += 1
                        finishProgressItem(.photos, index: index)
                    } catch {
                        try Task.checkCancellation()
                        failures.append(L("A photo could not sync: {0}", error.localizedDescription))
                        break
                    }
                }
                // Keep interrupted/failed work queued; a newer edit's marker
                // cannot be removed by this older batch's acknowledgement.
                if failures.isEmpty { completed[asset.localIdentifier] = batch.pending[asset.localIdentifier] }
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
            let size: Int64?
            let fingerprint: String?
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
                    pending.append(PendingFile(folder: folder, root: root, file: entry.url, date: entry.date,
                                               size: entry.size, fingerprint: entry.fingerprint))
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
                // Provider metadata is the inexpensive change detector. A
                // content digest is still required for a new or changed file,
                // but an unchanged receipt must not reread every byte on every
                // foreground pass. Receipts from older builds have no
                // fingerprint and deliberately take the slow path once.
                if let fingerprint = entry.fingerprint,
                   let receipt = preferences.receipts[key], receipt.sourceFingerprint == fingerprint {
                    finishProgressItem(.files, index: index)
                    return SourcePassResult()
                }
                let snapshot = try await SyncDisk.snapshot(file)
                defer { try? FileManager.default.removeItem(at: snapshot.directory) }
                try Task.checkCancellation()
                guard snapshot.sourceDate == entry.date, snapshot.sourceFingerprint == entry.fingerprint else {
                    throw SyncFailure(L("This file changed while preparing the backup. The next scan will check the oldest files again."))
                }
                if let receipt = preferences.receipts[key], receipt.revision == snapshot.digest {
                    // Upgrade a pre-fingerprint receipt after its one required
                    // verification without uploading the file again.
                    if receipt.sourceFingerprint != snapshot.sourceFingerprint {
                        preferences.receipts[key] = SyncReceipt(revision: receipt.revision, path: receipt.path,
                                                               sourceFingerprint: snapshot.sourceFingerprint)
                        save()
                    }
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
                preferences.receipts[key] = SyncReceipt(revision: snapshot.digest, path: path,
                                                       sourceFingerprint: snapshot.sourceFingerprint)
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
        if remote[path] == nil { remote[path] = try await client.backupObject(at: path) }
        if let existing = remote[path] {
            guard !existing.isFolder else { throw SyncFailure(L("A folder is blocking {0}.", file.lastPathComponent)) }
            if preferences.pendingUploads[checkpointKey] != nil {
                preferences.pendingUploads[checkpointKey] = nil
                persistPreferences()
            }
            for folder in existing.backupAncestorFolders where remote[folder.path] == nil {
                remote[folder.path] = folder
                didStoreBackup?(folder)
            }
            didStoreBackup?(existing)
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
        let sourceSize: Int64?
        let sourceFingerprint: String?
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
        let size: Int64?
        let fingerprint: String?
    }

    private static let metadataKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey, .fileSizeKey,
    ]

    private static func sourceMetadata(_ url: URL) throws -> (date: Date?, size: Int64?, fingerprint: String?) {
        let values = try url.resourceValues(forKeys: metadataKeys)
        guard values.isSymbolicLink != true else { throw SyncFailure(L("Symbolic links are not synced.")) }
        let modified = values.contentModificationDate
        let date = modified ?? values.creationDate
        let size = values.fileSize.map(Int64.init)
        // Some document providers omit or synthesize these fields. In that
        // case correctness wins: return no fingerprint and hash on each pass.
        let fingerprint: String?
        if let modified, modified.timeIntervalSince1970 > 0, let size, size >= 0 {
            fingerprint = "\(size):\(modified.timeIntervalSinceReferenceDate.bitPattern)"
        } else {
            fingerprint = nil
        }
        return (date, size, fingerprint)
    }

    static func datedFiles(in root: URL) async throws -> [DatedFile] {
        try await run {
            var failure: Error?
            guard let entries = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: Array(metadataKeys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                    failure = error
                    return false
                }) else { throw SyncFailure(L("This folder could not be read. Choose it again.")) }
            var files: [DatedFile] = []
            for case let url as URL in entries {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: metadataKeys)
                if values.isSymbolicLink == true { entries.skipDescendants(); continue }
                if values.isRegularFile == true {
                    let metadata = try sourceMetadata(url)
                    files.append(DatedFile(url: url, date: metadata.date, size: metadata.size,
                                           fingerprint: metadata.fingerprint))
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
                var sourceSize: Int64?
                var sourceFingerprint: String?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinatorError) { source in
                    do {
                        try Task.checkCancellation()
                        let before = try sourceMetadata(source)
                        try FileManager.default.copyItem(at: source, to: copy)
                        let after = try sourceMetadata(source)
                        guard before.date == after.date, before.size == after.size,
                              before.fingerprint == after.fingerprint else {
                            throw SyncFailure(L("This file changed while preparing the backup. The next scan will check the oldest files again."))
                        }
                        sourceDate = after.date
                        sourceSize = after.size
                        sourceFingerprint = after.fingerprint
                    } catch { copyError = error }
                }
                if let coordinatorError { throw coordinatorError }
                if let copyError { throw copyError }
                let digest = try hash(copy)
                let named = directory.appendingPathComponent(syncFilename(url.lastPathComponent, suffix: digest))
                try FileManager.default.moveItem(at: copy, to: named)
                return Snapshot(directory: directory, file: named, digest: digest, sourceDate: sourceDate,
                                sourceSize: sourceSize, sourceFingerprint: sourceFingerprint)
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
