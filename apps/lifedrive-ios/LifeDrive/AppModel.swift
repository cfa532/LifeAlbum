import Foundation
import SwiftUI

struct FileCopyActivity: Identifiable {
    let id: UUID
    let name: String
    let destination: String
    var destinationLabel: String { destination == "/" ? L("Files") : destination }
    var fileName: String
    var bytes: Int64 = 0
    var total: Int64 = 0
}

/// The app's one piece of shared state.
///
/// Every drive call goes through `DriveClient`, which is an actor, so this class
/// stays on the main actor and never touches the network itself. The rule the
/// sibling Tweet app learned the hard way applies here too: values cross the
/// boundary, models do not.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var showBackupSettings = false
    /// Set by a completed pairing: once setup closes, Auto sync opens and asks to sync photos and videos.
    @Published var offerPhotoSync = false
    private var startupTask: Task<Void, Never>?
    private var cacheMaintenance: Task<Void, Never>?
    enum Stage: Equatable {
        case checking
        case unpaired
        case ready
    }

    @Published private(set) var contentGeneration: UInt64 = 0
    @Published private(set) var stage: Stage = .checking
    @Published private(set) var identity: DeviceIdentity?
    @Published private(set) var objects: [DriveObject] = []
    @Published private(set) var backupObjects: [DriveObject] = []
    @Published private(set) var weChatVisible = false
    /// The user's WeChat backup shows on every client they pair; this phone's
    /// switch only shows the setup (and adds the guides) before the first backup.
    /// The ingester writes /WeChat/status.json after each backup; the archive
    /// files themselves sit too deep for the capped backup listing.
    var hasWeChatArchive: Bool { backupObjects.contains { !$0.isFolder && $0.path == "/WeChat/status.json" } }
    var weChatShown: Bool { weChatVisible || hasWeChatArchive }
    @Published private(set) var lineVisible = false
    /// LINE mirrors WeChat: this phone's switch reveals the setup until the first
    /// backup, and the node writes /LINE/status.json after each push so the
    /// backup then shows on every paired client. LINE Tier-1 is a plaintext media
    /// bucket, so there is no chat-backup password.
    var hasLineArchive: Bool { backupObjects.contains { !$0.isFolder && $0.path == "/LINE/status.json" } }
    var lineShown: Bool { lineVisible || hasLineArchive }
    @Published private(set) var backupTrash: [DriveObject] = []
    @Published private(set) var trashed: [DriveObject] = []
    @Published private(set) var shares: [ShareRecord] = []
    /// When the links last came from the node; reopening Sharing within 30 seconds
    /// does not ask again.
    private var sharesCheckedAt: Date?
    var sharesCheckedRecently: Bool { sharesCheckedAt.map { Date().timeIntervalSince($0) < 30 } ?? false }
    @Published private(set) var pending: [PendingDelivery] = []
    /// This user's devices, the enrollments waiting for approval, and the
    /// household's members. Held here rather than in the screen that shows
    /// them: see `loadDevices()`.
    @Published private(set) var devices: [[String: HproseValue]] = []
    @Published private(set) var devicesLoading = false
    @Published private(set) var pendingDevices: [[String: HproseValue]] = []
    @Published private(set) var members: [[String: HproseValue]] = []
    /// Bumped when media arrives, so visible rows can retry the local fallback
    /// as well as fetching the node's shared poster.
    @Published private(set) var mediaGeneration = 0
    private var devicesTask: Task<Void, Never>?
    private var devicesRequestID: UUID?
    private var deviceNameRevision = 0
    private var renamingDevices: Set<String> = []
    private var settingsTask: Task<Void, Never>?
    private var settingsRequestID: UUID?
    private var storageTask: Task<Void, Never>?
    @Published private(set) var settingsLoading = false
    @Published private(set) var storage: StorageSettings?
    private var profileRevision = 0
    @Published private(set) var profile: OwnerProfile?
    @Published private(set) var serverVersion = ""
    /// Leither's name for the node, shown in place of its ID.
    @Published private(set) var nodeName = ""
    var nodeLabel: String? { identity.map { nodeName.isEmpty ? $0.nodeID : nodeName } }
    @Published var busy = false
    @Published private(set) var clearingCache = false

    func clearCache() {
        guard !clearingCache else { return }
        clearingCache = true
        let chatCacheEpoch=ChatPageCache.shared.invalidate()
        Task {
            defer { clearingCache = false }
            var succeeded = true
            // Clear only disposable reads; upload snapshots and export copies
            // have separate lifetimes and must remain available to their owners.
            do { try await ThumbnailStore.shared.clear() } catch { succeeded = false }
            do { try await TextPeek.shared.clear() } catch { succeeded = false }
            do { try await FileCache.shared.clear() } catch { succeeded = false }
            do { try await DownloadedContentCache.shared.clear() } catch { succeeded = false }
            do { try await ChatPageCache.shared.clearFiles(epoch:chatCacheEpoch) } catch { succeeded = false }
            mediaGeneration += 1
            URLCache.shared.removeAllCachedResponses()
            if succeeded { showToast(L("Cache cleared.")) }
            else { message = L("Some cached files could not be removed. Try again.") }
        }
    }

    @Published var mediaViewerPresented = false
    @Published var message: String?
    private var foregroundRefresh: Task<Void, Never>?
    private var foregroundRefreshID: UUID?
    private(set) var isForeground = false
    /// Files picked for upload and not yet confirmed, for this identity. See
    /// PendingUploads.swift.
    @Published private(set) var uploadQueue: [PendingUpload] = []
    private var activeUpload: (id: UUID, task: Task<DriveObject?, Error>)?
    @Published private(set) var savingUploads: Set<UUID> = []
    private var uploadWorker: Task<Void, Never>?
    @Published private(set) var uploadsPaused = false
    @Published private(set) var uploadBackgroundRequested = false
    private var uploadSessionProgress: [UUID: Double] = [:]
    private lazy var uploadBackground: ContinuedTransferExecution = {
        let background = ContinuedTransferExecution(.files)
        background.didStart = { [weak self] in
            guard let self else { return }
            if self.uploadWorker == nil || self.uploadWorker?.isCancelled == true {
                Task { await self.runUploads() }
            }
        }
        background.didExpire = { [weak self] in
            guard let self, let scope = self.identity?.cacheIdentity else { return }
            // The system Stop button and expiration both preserve the queue.
            // Never silently restart a stopped session on the next foreground.
            self.uploadsPaused = true
            PendingUploads.setPaused(true, scope: scope)
            self.uploadBackgroundRequested = false
            self.uploadWorker?.cancel()
        }
        return background
    }()
    @Published private(set) var fileCopies: [FileCopyActivity] = []
    private var copyTasks: [UUID: Task<Void, Never>] = [:]
    private var lastCopyTask: Task<Void, Never>?
    private lazy var copyBackground: ContinuedTransferExecution = {
        let background = ContinuedTransferExecution(.copies)
        background.didExpire = { [weak self] in
            self?.cancelFileCopies()
            self?.message = L("Copying was interrupted. Try Copy to Files again.")
        }
        return background
    }()

    /// Keeps emptying a trash after the app leaves the screen (iOS 26). The
    /// system Stop button or expiry ends it between items; what was deleted
    /// stays deleted and emptyTrash reports the count.
    private var trashBackgroundStopped = false
    private lazy var trashBackground: ContinuedTransferExecution = {
        let background = ContinuedTransferExecution(.trash)
        background.didExpire = { [weak self] in self?.trashBackgroundStopped = true }
        return background
    }()

    private func cancelFileCopies() {
        copyTasks.values.forEach { $0.cancel() }
        copyTasks.removeAll(); lastCopyTask = nil; fileCopies = []
        copyBackground.finish(success: false)
    }

    private func enqueueFileCopy(name: String, destination: String, background: Bool = true,
                                 operation: @escaping @MainActor (UUID) async throws -> Void) {
        guard let expected = identity else { message = L("Connect to your node first."); return }
        let generation = contentGeneration
        let id = UUID(), previous = lastCopyTask
        fileCopies.append(FileCopyActivity(id: id, name: name, destination: destination, fileName: name))
        if background { _ = copyBackground.request() }
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                self.copyTasks[id] = nil
                self.fileCopies.removeAll { $0.id == id }
                if self.fileCopies.isEmpty { self.copyBackground.finish(success: true); self.lastCopyTask = nil }
            }
            guard !Task.isCancelled, self.identity == expected, self.contentGeneration == generation else { return }
            do { try await operation(id) }
            catch {
                if !Task.isCancelled, self.identity == expected, self.contentGeneration == generation { self.report(error) }
            }
        }
        copyTasks[id] = task; lastCopyTask = task
    }

    func startFileCopy(_ objects: [DriveObject], to destination: String) {
        guard !objects.isEmpty else { return }
        enqueueFileCopy(name: objects.count == 1 ? objects[0].displayName : L("{0} items", objects.count), destination: destination) { [weak self] _ in
            await self?.copy(objects, to: destination)
        }
    }

    func startNetworkCopy(_ target: NetworkShareTarget, to destination: String, named name: String) async {
        // A node that copies whole folders by itself needs no background session:
        // the work runs there whatever happens to this phone. Ask before
        // enqueueing, because the session request belongs to the phone-driven
        // path only.
        var nodeRunsIt = false
        if let client, let capabilities = try? await client.householdCall("network.list") {
            nodeRunsIt = capabilities["import_folder"]?.boolValue == true
        }
        enqueueFileCopy(name: name, destination: destination, background: !nodeRunsIt) { [weak self] id in
            guard let self else { return }
            try await self.copyNetworkToFiles(target, to: destination, named: name) { file, bytes, total in
                guard let index = self.fileCopies.firstIndex(where: { $0.id == id }) else { return }
                self.fileCopies[index].fileName = file
                self.fileCopies[index].bytes = bytes; self.fileCopies[index].total = total
                if total > 0 { self.copyBackground.update(fraction: Double(bytes) / Double(total), message: file) }
            }
        }
    }

    /// The node copies the whole tree itself: one command starts the job, and
    /// this loop only watches while the app is open. When the app is not open
    /// nothing is lost; the files appear in the destination folder regardless.
    private func runNodeFolderImport(_ client: DriveClient, target: NetworkShareTarget, to parent: String,
                                     named name: String, progress: (String, Int64, Int64) -> Void) async throws {
        let begun = try await client.householdCall("network.import_folder",
            ["id": target.drive.id, "path": target.entry.path, "destination_parent": parent, "name": name,
             "operation_id": UUID().uuidString])
        guard let jobID = begun["job_id"]?.stringValue, !jobID.isEmpty else {
            throw HouseholdError(L("The node refused this request."))
        }
        // The command took; say so at once, because this may be the last moment
        // the person looks at the app before walking away.
        showToast(L("Copying in the backend."))
        progress(name, 0, 0)
        var unreachable = 0
        while true {
            try Task.checkCancellation()
            if isForeground, let status = try? await client.householdCall("network.import_status",
                ["id": jobID, "operation_id": UUID().uuidString]) {
                unreachable = 0
                let file = status["current"]?.stringValue ?? name
                let done = Int64(status["bytes_done"]?.intValue ?? 0)
                let total = Int64(status["bytes_total"]?.intValue ?? 0)
                progress(file, total > 0 ? done : 0, total)
                switch status["state"]?.stringValue ?? "" {
                case "complete":
                    await refresh()
                    if !copyBackground.isGranted { showToast(L("Copied to {0}", parent)) }
                    return
                case "failed":
                    if let error = status["error"]?.stringValue, !error.isEmpty { throw HouseholdError(error) }
                    throw HouseholdError(L("The request could not be completed."))
                default: break
                }
            } else {
                // A backgrounded app does not ask; a node that stops answering
                // altogether ends the watch, never the copy itself.
                unreachable += isForeground ? 1 : 0
                if unreachable > 20 { throw HouseholdError(L("Your node could not be reached.")) }
            }
            try await Task.sleep(for: .seconds(3))
        }
    }

    private var hasStarted = false
    @Published var sharedFileLink: SharedFileLink?
    /// Whether the setup sheet is showing, as Android's `pairing`. It opens by
    /// itself on an unpaired phone and can be closed to look around; an empty
    /// page, or Settings -> Set up users, opens it again.
    @Published var pairing = false
    /// The match code a device manager has to confirm, set only while this
    /// device is waiting in the approval queue.
    @Published private(set) var pairingCode: String?
    /// A brief confirmation, for things that finish and get out of the way. An
    /// alert would need dismissing, which is the wrong shape for "that worked".
    @Published var toast: String?

    private var toastTask: Task<Void, Never>?

    func showToast(_ text: String, duration: Duration = .seconds(3)) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// Progress uses job IDs so files with the same name remain independent.
    @Published private(set) var transfers: [UUID: Double] = [:]

    private(set) var client: DriveClient?
    private var backupClient: DriveClient?
    func client(for object: DriveObject) -> DriveClient? { object.isBackup ? backupClient : client }
    private func listing(in area: DriveArea) -> [DriveObject] { area.isFiles ? objects : backupObjects }
    let autoSync = AutoSync()

    private struct FileChange {
        var backups = false
        var added: [DriveObject] = []
        var removed: [DriveObject] = []
        var removedRoots: Set<String> = []
        var lockedRoots: Set<String> = []
        var trashAdded: [DriveObject] = []
        var trashRemoved: [DriveObject] = []
    }
    private var fileChanges: [UUID: FileChange] = [:]
    private var listingRevision = 0
    private var refreshSequence = 0
    private var hasBackupListing = false
    private var backupListingComplete = false
    private var listedPhotoBackup: String?
    private var backupListingRequestID: UUID?
    private var observingPhotoReceipts = false
    private var backupChangeRefresh: Task<Void, Never>?
    private var backupChangeRefreshID: UUID?
    private var backupListingChangePending = false

    func isChangingFile(_ path: String, area: DriveArea = .files) -> Bool {
        return fileChanges.values.filter { $0.backups == !area.isFiles }.contains { change in
            change.added.contains { path == $0.path || path.hasPrefix($0.path + "/") } ||
            change.removedRoots.union(change.lockedRoots).contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }

    // MARK: - Pairing

    func start() async {
        if let startupTask { await startupTask.value; return }
        let task = Task { await self.startOnce() }
        startupTask = task
        await task.value
        if !hasStarted { startupTask = nil }
    }

    private func startOnce() async {
        guard !hasStarted else { return }
        hasStarted = true
        ContentReset.changed = { [weak self] credential, mode in self?.reconcileReset(credential, mode: mode) }
        guard let stored = DeviceIdentityStore.current() else {
            // A locked device before its first unlock may not expose its
            // Keychain identity yet. Allow the next foreground visit to retry.
            hasStarted = false
            stage = .unpaired
            return
        }
        // What the drive held when the app was last open, before anything is
        // asked of the network. A paired phone has no reason to sit on a
        // spinner through a sign-in, an access check, drive_open and a listing
        // to be told what it already knew.
        objects = DriveListingCache.load(nodeID: stored.cacheIdentity)
        loadObservedTimes()
        noteSeen(objects)
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--wechat-backup-check-") || $0 == "--heic-preview-checks" }) {
            // Keep the physical phone awake for the explicitly requested network checks.
            UIApplication.shared.isIdleTimerDisabled = true
        }
        // Own the diagnostic task independently of startup-view cancellation
        // and File Provider's background enumeration refresh.
        Task {
            if ProcessInfo.processInfo.arguments.contains("--cleanup-files-checks") {
                await FilesIntegrationCheck.cleanupVerifiedFixtures(identity: stored)
                await refresh()
            }
            if ProcessInfo.processInfo.arguments.contains("--preview-checks") {
                await PreviewChecks.run(identity: stored)
            }
            if ProcessInfo.processInfo.arguments.contains("--heic-preview-checks") {
                await PreviewChecks.run(identity: stored, heicOnly: true)
            }
            for mode in ["off", "on", "verify", "attachments", "documents"] where ProcessInfo.processInfo.arguments.contains("--wechat-backup-check-" + mode) {
                await WeChatBackupCheck.run(identity: stored, mode: mode)
            }
        }
#endif
        await adopt(stored)
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--files-integration-check") {
            await FilesIntegrationCheck.run(identity: stored)
        }
#endif
    }

    func pair(with data: Data, displayName: String, deviceLabel: String, recoverySecret: String = "") async {
        let ownerName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ownerName.isEmpty else {
            message = L("Enter your name before pairing.")
            return
        }
        let trimmedLabel = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmedLabel.isEmpty ? defaultPairingDeviceName() : trimmedLabel
        // A retry or a later pairing starts from the name typed here.
        UserDefaults.standard.set(ownerName, forKey: pairingUserNameKey)
        busy = true
        defer { busy = false; pairingCode = nil }
        do {
            if let previous = identity?.household {
                try await FilesIntegration.shared.setEnabled(false, credential: previous)
            }
            let data = try CompactIdentity.expanded(data)
            let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let installed: DeviceIdentity
            if (raw?["type"] as? String) != "lifedrive-device-identity" {
                installed = try await HouseholdClient.pair(data: data, displayName: ownerName, label: label,
                                                           recoverySecret: recoverySecret) { [weak self] code in
                    self?.pairingCode = code
                }
            } else {
                // A key-auth identity file names the device it was made for ("Primary
                // browser"). On this phone, Settings should show the name typed on the
                // pairing screen, as it does for a household device.
                var bundle = raw ?? [:]
                bundle["label"] = String(label.prefix(80))
                installed = try DeviceIdentityStore.install(bundle: try JSONSerialization.data(withJSONObject: bundle),
                                                            expecting: LifeDrive.appID)
            }
            // Set before adopt, which closes the setup sheet; its onDismiss opens Auto sync.
            offerPhotoSync = true
            await adopt(installed)
            if (raw?["type"] as? String) == "lifedrive-device-identity" { await nameLegacyOwner(ownerName) }
            await placeGuide()
        } catch {
            offerPhotoSync = false
            message = error.localizedDescription
            stage = .unpaired
        }
    }

    /// The setup switch is local to this enrollment (an existing archive shows on
    /// every enrollment); capture remains a separate shared switch. Revealing the
    /// section drops the backup's user guide in Files; turning capture on in Synced
    /// refreshes it (placeChatGuide), so the guide tracks the current app version.
    func setWeChatVisible(_ visible: Bool) async throws {
        guard let expected = identity, expected.household != nil else {
            throw HouseholdError(L("Not connected"))
        }
        // Visibility belongs to this phone. Never change the shared capture switch
        // merely because another device wants to view the same user's archives.
        if visible { await placeChatGuide("WeChat") }
        guard identity?.cacheIdentity == expected.cacheIdentity else { throw CancellationError() }
        UserDefaults.standard.set(visible, forKey: "lifedrive.wechat-visible." + expected.cacheIdentity)
        weChatVisible = visible
        await refresh(automatically: true)
        await refreshBackups(automatically: true)
    }

    /// Drop a chat backup's user guide into the drive's Files when that backup is
    /// turned on, overwriting a copy already at the root so an app update refreshes
    /// the guide. English always, plus the phone's language when the app is
    /// translated into it. Best effort: a failure here never blocks the switch.
    func placeChatGuide(_ app: String) async {
        guard let expected = identity, let client else { return }
        do {
            let present = try await client.list(requireComplete: true)
                .filter { !$0.isFolder && $0.parentPath == "/" }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-guide-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            for guide in try ChatGuide.files(app) {
                guard identity?.cacheIdentity == expected.cacheIdentity else { return }
                let file = folder.appendingPathComponent(guide.name)
                try guide.text.write(to: file)
                let existing = present.first { $0.displayName == guide.name }
                _ = try await client.upload(file, into: "/", kind: driveKind(for: guide.name),
                                            replacingContentID: existing?.contentID) { _ in }
            }
            await refresh(automatically: true)
        } catch {
            message = phrase(error)
        }
    }

    /// Reveal LINE's setup in Synced for this phone. Visibility is local to this
    /// enrollment (an existing archive shows on every one); the capture switch is
    /// the separate shared control written on Synced. Revealing the section drops
    /// LINE's user guide in Files, as WeChat's does; turning capture on refreshes it.
    func setLineVisible(_ visible: Bool) async throws {
        guard let expected = identity, expected.household != nil else {
            throw HouseholdError(L("Not connected"))
        }
        if visible { await placeChatGuide("LINE") }
        guard identity?.cacheIdentity == expected.cacheIdentity else { throw CancellationError() }
        UserDefaults.standard.set(visible, forKey: "lifedrive.line-visible." + expected.cacheIdentity)
        lineVisible = visible
        await refresh(automatically: true)
        await refreshBackups(automatically: true)
    }

    /// First pairing leaves the user guide in the drive's Files: English, and the
    /// phone's language when it is translated. A file already there is left alone,
    /// so pairing a second device does not add duplicates.
    private func placeGuide() async {
        guard let client else { return }
        do {
            let present = Set(try await client.list().filter { $0.parentPath == "/" }.map(\.displayName))
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lepan-guide-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            for guide in try WelcomeGuide.files() where !present.contains(guide.name) {
                let file = folder.appendingPathComponent(guide.name)
                try guide.text.write(to: file)
                _ = try await client.upload(file, into: "/", kind: driveKind(for: guide.name), progress: { _ in })
            }
            await refresh(automatically: true)
        } catch {
            message = phrase(error)
        }
    }

    /// A key-auth identity has no account to carry the name typed on the pairing
    /// screen, so it was dropped and Settings showed "Add username". The node's
    /// profile is where that name lives. Only an empty name is filled; one set
    /// from another device of this owner is kept.
    private func nameLegacyOwner(_ name: String) async {
        guard client != nil else { return }
        do {
            let current = try await client!.profile()
            guard current.displayName.isEmpty else { return }
            if let failure = await setProfile(displayName: name, bio: current.bio) { message = failure }
        } catch {
            message = phrase(error)
        }
    }

    func mediaArrived() { mediaGeneration += 1 }

    func videoPoster(for object: DriveObject) async -> UIImage? { await previewThumbnail(for: object) }

    /// Carry a visible thumbnail into fullscreen without an asynchronous cache lookup.
    private let previewHandoffs: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 96
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private func previewHandoffKey(_ object: DriveObject) -> NSString {
        "\(identity?.cacheIdentity ?? "unpaired"):\(mediaGeneration):\(object.storageKey)" as NSString
    }
    func previewHandoff(for object: DriveObject) -> UIImage? {
        previewHandoffs.object(forKey: previewHandoffKey(object))
    }
    func rememberPreview(_ image: UIImage, for object: DriveObject) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        previewHandoffs.setObject(image, forKey: previewHandoffKey(object), cost: cost)
    }

    func previewThumbnail(for object: DriveObject, prefetch: Bool = false) async -> UIImage? {
        if let cached = await ThumbnailStore.shared.cachedPreview(for: object) { return cached }
        if let assetID = autoSync.localPhotoIdentifier(for: object),
           let image = await ThumbnailStore.shared.photoLibraryThumbnail(for: object, assetID: assetID) { return image }
        let local = await FileCache.shared.completedCopy(of: object)
        return await ThumbnailStore.shared.thumbnail(for: object, at: local, client: client(for: object), prefetch: prefetch)
    }

    /// Loads My devices, in a task this model owns.
    ///
    /// It used to run in the screen's own `.task`, and never finished. My
    /// devices is pushed from a NavigationLink, so every publish from this
    /// model re-evaluates that destination and cancels the task it started --
    /// and `NodeEndpoint.current()` answers a cancelled task with nothing, so
    /// each attempt died before it reached the network. Five minutes on that
    /// screen produced nine requests and an empty list. Pull to refresh worked
    /// only because its task is not tied to the view.
    ///
    /// An unstructured task does not inherit that cancellation, and the rows
    /// live here, so a screen rebuilt mid-flight still finds them when it
    /// returns. `devicesTask` keeps a second call from starting on top of the
    /// first, which is what the rebuilding would otherwise cause.
    private var approvalWatch: Task<Void, Never>?

    /// Watches for the approval request a device invitation brings, whatever
    /// page is showing, so the floating approve button can appear. Polling is
    /// bounded by the node's ten-minute invitation window and stops once a
    /// request is listed: every call is a round trip to the node.
    func watchForApprovalRequests() {
        approvalWatch?.cancel()
        let expected = identity
        let started = Date()
        approvalWatch = Task { [weak self] in
            while let self, self.pendingDevices.isEmpty, self.sameDevice(as: expected),
                  Date() < started.addingTimeInterval(600) {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                if self.isForeground && !NodeConnection.shared.offline { self.loadDevices(automatically: true) }
            }
            // No toast when the request arrives: the floating Approve prompt appears
            // on whatever page this phone is on, and a toast only repeated it.
        }
    }

    /// Approves a device waiting in the queue, from the floating button or
    /// from My devices.
    func approveDevice(_ request: [String: HproseValue]) async {
        await manageDevice("devices.approve", ["request_id": request["request_id"]?.stringValue ?? "",
                                               "verification_code": request["verification_code"]?.stringValue ?? ""])
    }

    func loadDevices(automatically: Bool = false) {
        guard devicesTask == nil, let client else { return }
        let request = UUID()
        devicesRequestID = request
        devicesLoading = true
        let administrator = identity?.household?.administrator == true
        let expected = identity
        let revision = deviceNameRevision
        devicesTask = Task { [weak self] in
            defer {
                if self?.devicesRequestID == request {
                    self?.devicesTask = nil
                    self?.devicesLoading = false
                    if self?.deviceNameRevision != revision { self?.loadDevices(automatically: automatically) }
                }
            }
            do {
                let listing = try await client.householdCall("devices.list")
                guard let self, !Task.isCancelled, self.devicesRequestID == request,
                      self.sameDevice(as: expected), self.deviceNameRevision == revision,
                      self.renamingDevices.isEmpty else { return }
                self.devices = (listing["devices"]?.listValue ?? []).compactMap(\.mapValue)
                    .sorted { ($0["added_at"]?.intValue ?? 0) < ($1["added_at"]?.intValue ?? 0) }
                if let expected, let deviceID = expected.household?.deviceID,
                   !self.renamingDevices.contains(deviceID),
                   let row = self.devices.first(where: { $0["id"]?.stringValue == deviceID }),
                   let name = row["label"]?.stringValue {
                    try self.synchronizeDeviceName(name, expected: expected)
                }
                self.pendingDevices = (listing["pending"]?.listValue ?? []).compactMap(\.mapValue)
                self.saveNodeInfo()
                guard administrator else { return }
                let household = try await client.householdCall("household.members")
                guard !Task.isCancelled, self.devicesRequestID == request,
                      self.sameDevice(as: expected) else { return }
                self.members = (household["members"]?.listValue ?? []).compactMap(\.mapValue)
                self.saveNodeInfo()
            } catch {
                guard !Task.isCancelled, self?.devicesRequestID == request,
                      self?.sameDevice(as: expected) == true else { return }
                self?.reportRefresh(error, automatically: automatically)
            }
        }
    }

    /// Runs one My devices operation, then reloads the list it changed.
    func manageDevice(_ op: String, _ values: [String: String]) async {
        if op == "devices.rename" {
            if let error = await renameDevice(values["device_id"] ?? "", to: values["label"] ?? "") {
                message = error
            }
            return
        }
        guard let client else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await client.householdCall(op, values)
            if op == "devices.revoke", values["device_id"] == identity?.household?.deviceID {
                await forgetIdentity(removeAccessFirst: false)
                return
            }
            loadDevices()
        } catch {
            report(error)
        }
    }

    /// Asks the node to remove this phone from the account, so the inviting phone's list does not keep it as
    /// active. The node refuses when this is its last manager or last phone, and may be out of reach; forgetting
    /// goes ahead either way, because the key is gone regardless.
    private func removeThisDeviceFromNode() async {
        guard let client, let deviceID = identity?.household?.deviceID, !deviceID.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = try? await client.householdCall("devices.revoke", ["device_id": deviceID]) }
            group.addTask { try? await Task.sleep(for: .seconds(8)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// `removeAccessFirst` is false when the node was just asked to remove this phone.
    func forgetIdentity(removeAccessFirst: Bool = true) async {
        cancelFileCopies()
        cancelSettingsLoad()
        if let credential = identity?.household {
            do { try await FilesIntegration.shared.setEnabled(false, credential: credential) }
            catch { report(error); return }
        }
        if removeAccessFirst { await removeThisDeviceFromNode() }
        await autoSync.forget()
        let chatCacheEpoch=ChatPageCache.shared.invalidate()
        try? await ChatPageCache.shared.clearFiles(epoch:chatCacheEpoch)
        ChatKeyStore.forget()
        uploadWorker?.cancel()
        uploadBackground.finish(success: false)
        uploadBackgroundRequested = false
        uploadsPaused = false
        await uploadWorker?.value
        uploadQueue = []
        if let scope = identity?.cacheIdentity { PendingUploads.forget(scope: scope) }
        SharedInbox.clear()
        await client?.signOut()
        if let nodeID = identity?.cacheIdentity {
            await NetworkListingCache.shared.forget(scope: nodeID)
            DriveListingCache.forget(nodeID: nodeID)
            DriveListingCache.forget(nodeID: nodeID + ".backups")
            DriveClient.forgetDrive(nodeID: nodeID)
        }
        if let identity { NodeInfoCache.forget(identity) }
        cancelDevicesLoad()
        devices = []; pendingDevices = []; members = []; serverVersion = ""; nodeName = ""
        DeviceIdentityStore.forget()
        client = nil
        backupClient = nil
        observePhotoReceipts(false)
        cancelBackupChangeRefresh()
        backupObjects = []; backupTrash = []
        hasBackupListing = false
        backupListingComplete = false
        listedPhotoBackup = nil
        backupListingRequestID = nil
        identity = nil
        weChatVisible = false
        lineVisible = false
        NodeConnection.shared.reset()
        foregroundRefresh?.cancel()
        refreshSequence += 1
        fileChanges.removeAll()
        observedTimes = [:]
        UserDefaults.standard.removeObject(forKey: Self.observedTimesStoreKey)
        listingRevision += 1
        deviceNameRevision += 1
        renamingDevices.removeAll()
        objects = []; trashed = []; shares = []; sharesCheckedAt = nil; pending = []; storage = nil; profile = nil
        stage = .unpaired
    }

    private func reconcileReset(_ credential: HouseholdCredential, mode: String) {
        guard let stored = identity, stored.household?.userID == credential.userID,
              stored.nodeID == credential.nodeID else { return }
        cancelFileCopies()
        contentGeneration = ContentReset.generation(credential)
        listingRevision += 1; refreshSequence += 1
        foregroundRefresh?.cancel(); uploadWorker?.cancel()
        uploadBackground.finish(success: false)
        uploadBackgroundRequested = false
        fileChanges = [:]; objects = []; backupObjects = []; trashed = []; backupTrash = []; shares = []; sharesCheckedAt = nil; pending = []
        observedTimes = [:]; persistObservedTimes()
        DriveListingCache.forget(nodeID: stored.cacheIdentity)
        DriveListingCache.forget(nodeID: stored.cacheIdentity + ".backups")
        hasBackupListing = false
        backupListingComplete = false
        backupListingRequestID = nil
        for index in uploadQueue.indices { uploadQueue[index].checkpoint = nil; uploadQueue[index].checkpointGeneration = contentGeneration }
        PendingUploads.save(uploadQueue, scope: stored.cacheIdentity)
        autoSync.resetServerState(mode: mode, generation: contentGeneration)
        showToast(mode == "empty" ? L("Drive reset. Backups are paused until you tap Sync now.") : L("Drive reset. Refreshing your files and rebuilding enabled backups."))
        Task { [weak self] in
            await NetworkListingCache.shared.forget(scope: stored.cacheIdentity)
            await self?.adopt(stored)
        }
    }

    private func adopt(_ stored: DeviceIdentity) async {
        cancelFileCopies()
        uploadWorker?.cancel()
        uploadBackground.finish(success: false)
        uploadBackgroundRequested = false
        await uploadWorker?.value
        hasStarted = true
        observePhotoReceipts(false)
        cancelBackupChangeRefresh()
        foregroundRefresh?.cancel()
        refreshSequence += 1
        cancelSettingsLoad()
        cancelDevicesLoad()
        identity = stored
        weChatVisible = UserDefaults.standard.bool(forKey: "lifedrive.wechat-visible." + stored.cacheIdentity)
        lineVisible = UserDefaults.standard.bool(forKey: "lifedrive.line-visible." + stored.cacheIdentity)
        contentGeneration = stored.household.map(ContentReset.generation) ?? 0
        let savedBackups = DriveListingCache.readSnapshot(nodeID: stored.cacheIdentity + ".backups")
        backupObjects = savedBackups?.objects ?? []
        backupTrash = []
        hasBackupListing = savedBackups != nil
        backupListingComplete = savedBackups?.isComplete == true
        listedPhotoBackup = savedBackups?.lastSavedPhotoBackup
        backupListingRequestID = nil
        noteSeen(backupObjects)
        uploadQueue = PendingUploads.load(scope: stored.cacheIdentity)
        uploadsPaused = PendingUploads.isPaused(scope: stored.cacheIdentity)
        for index in uploadQueue.indices where (uploadQueue[index].checkpointGeneration ?? 0) != contentGeneration {
            uploadQueue[index].checkpoint = nil; uploadQueue[index].checkpointGeneration = contentGeneration
        }
        PendingUploads.save(uploadQueue, scope: stored.cacheIdentity)
        let cached = NodeInfoCache.load(for: stored)
        storage = stored.household?.administrator == false ? nil : cached.storage
        profile = cached.profile
        serverVersion = cached.version
        nodeName = cached.nodeName
        devices = cached.devices.map { $0.mapValues(HproseValue.string) }
        members = stored.household?.administrator == true
            ? cached.members.map { $0.mapValues(HproseValue.string) } : []
        pendingDevices = []
        let drive = DriveClient(identity: stored)
        client = drive
        NodeConnection.shared.configure(nodeID: stored.nodeID,
            checkImmediately: UIApplication.shared.applicationState != .background) { try await drive.probeNode() }
        NodeConnection.shared.recovered = { [weak self] in
            Task { [weak self] in
                guard let self, self.isForeground else { return }
                await self.refresh(automatically: true)
                self.loadDevices(automatically: true)
                self.loadSettings(automatically: true)
            }
        }
        let backups = DriveClient(identity: stored, backups: true)
        backupClient = backups
        autoSync.didCheckPhotoBackups = { [weak self] in
            guard let self, self.sameDevice(as: stored) else { return }
            self.backupReceiptsChanged()
        }
        autoSync.didStoreBackup = { [weak self] object in
            guard let self, self.sameDevice(as: stored), object.isBackup else { return }
            // The stamp from noteChanged keeps this row when a listing begun
            // before this commit returns without it (see refreshBackups).
            self.noteChanged([object])
            self.backupObjects.removeAll { $0.path == object.path }
            self.backupObjects.append(object)
            self.backupObjects = self.applyingFileChanges(to: self.backupObjects, backups: true)
            self.saveBackupListing()
        }
        // Show the restored Files listing before backup initialization suspends
        // to reconcile iOS background transfers. Startup owns that work, so
        // replacing the opening screen does not cancel it.
        stage = .ready
        await autoSync.configure(identity: stored, client: backups)
        guard !Task.isCancelled, sameDevice(as: stored) else { return }
        observePhotoReceipts(isForeground)
        // Background processing restores only the backup identity and workers.
        // UI listings, profiles and health checks consume the limited grant.
        guard UIApplication.shared.applicationState != .background else { return }
        do {
            try await drive.openDrive()
            guard !Task.isCancelled, sameDevice(as: stored) else { return }
            stage = .ready
            await refresh(automatically: true)
            // Off the critical path: the version is for the settings screen and
            // is no reason to hold the whole app on a spinner for another round
            // trip, which on a slow connection is what it was doing.
            if let version = try? await drive.health().version, sameDevice(as: stored) {
                serverVersion = version
                saveNodeInfo()
            }
            if let name = try? await drive.nodeName(), sameDevice(as: stored) {
                nodeName = name
                saveNodeInfo()
            }
        } catch {
            // A phone that cannot reach its node is not an unpaired phone. The
            // identity stays; reachability retries update the quiet Offline row.
            guard !Task.isCancelled, sameDevice(as: stored) else { return }
            stage = .ready
            reportRefresh(error, automatically: true)

        }
        // The launch-time scenePhase event fires before the identity has
        // loaded, so files the share extension left while the app was closed
        // start here rather than waiting for the next foreground transition.
        await refreshProfile()
        importSharedInbox()
    }

    // MARK: - Reading

    /// Resume reads after the phone has had a moment to restore its connection.
    /// Background entry prevents new automatic reads, but lets already-started
    /// finite reads finish using whatever execution time iOS still permits.
    func setForegroundActive(_ active: Bool) {
        guard isForeground != active else { return }
        isForeground = active
        cacheMaintenance?.cancel()
        cacheMaintenance = nil
        if active {
            cacheMaintenance = Task {
                while !Task.isCancelled {
                    await MediaCachePolicy.shared.sweep()
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
        }
        observePhotoReceipts(active)
        NodeConnection.shared.setActive(active)
        if !active && !uploadBackground.isGranted {
            // A queued request is not a grant. Its handler can resume this
            // worker later; meanwhile retain the confirmed upload checkpoint.
            uploadWorker?.cancel()
        }
        if active {
            if !hasStarted { Task { await self.start() } }
            if !NodeConnection.shared.offline { scheduleForegroundRefresh() }
            importSharedInbox()
        }
    }

    /// Listen only while the browser is foregrounded. The durable marker covers
    /// receipts written while suspended; no timer or background grant is needed.
    private func observePhotoReceipts(_ enabled: Bool) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        let name = PhotoBackupStore.receiptChangedNotification as CFString
        if !enabled {
            if observingPhotoReceipts {
                CFNotificationCenterRemoveObserver(center, observer, CFNotificationName(rawValue: name), nil)
            }
            observingPhotoReceipts = false
            backupListingChangePending = false
            return
        }
        guard !observingPhotoReceipts else { return }
        CFNotificationCenterAddObserver(center, observer, { _, observer, _, _, _ in
            guard let observer else { return }
            let model = Unmanaged<AppModel>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor [weak model] in model?.backupReceiptsChanged() }
        }, name, nil, .deliverImmediately)
        observingPhotoReceipts = true
    }

    private func backupReceiptsChanged() {
        guard isForeground, identity != nil, backupClient != nil else { return }
        backupListingChangePending = true
        scheduleBackupChangeRefresh()
    }

    /// Account changes and explicit superseding requests can cancel this work;
    /// changing scene phase alone must not cancel an in-flight listing.
    private func cancelBackupChangeRefresh() {
        backupChangeRefresh?.cancel()
        backupChangeRefresh = nil
        backupChangeRefreshID = nil
    }

    private func scheduleBackupChangeRefresh() {
        guard isForeground, backupListingChangePending, backupChangeRefresh == nil,
              backupListingRequestID == nil, let expected = identity else { return }
        let refreshID = UUID()
        backupChangeRefreshID = refreshID
        backupChangeRefresh = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.backupChangeRefreshID == refreshID {
                    self.backupChangeRefresh = nil
                    self.backupChangeRefreshID = nil
                    // Only a new foreground event can request another check.
                    self.scheduleBackupChangeRefresh()
                }
            }
            // Merge a burst of receipt notifications into one marker comparison.
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, self.isForeground, self.sameDevice(as: expected) else { return }
            self.backupListingChangePending = false
            await self.refreshBackups(automatically: true)
        }
    }

    /// Stages what the share extension received while this app was closed,
    /// then continues any upload an interruption stopped. A worker still
    /// unwinding from that interruption finishes first, so the retry starts a
    /// fresh pass that sees these files too.
    private func importSharedInbox() {
        guard !SharedInbox.isEmpty || !uploadQueue.isEmpty else { return }
        let unwinding = uploadWorker
        Task { [weak self] in
            await unwinding?.value
            await self?.stageSharedInbox()
        }
    }

    /// Each file another app shared becomes an ordinary queued upload into
    /// the folder named after that app; the node creates the folder.
    private func stageSharedInbox() async {
        guard let scope = identity?.cacheIdentity else { return }
        var imported = 0
        for record in SharedInbox.load() {
            // A crash between saving the queue and clearing the inbox leaves
            // both copies; the queue already holds this file.
            if uploadQueue.contains(where: { $0.parentPath == "/" + record.folder && $0.name == record.name }) {
                SharedInbox.remove(record)
                continue
            }
            let source = SharedInbox.fileURL(for: record)
            guard FileManager.default.fileExists(atPath: source.path) else {
                SharedInbox.remove(record)
                continue
            }
            do {
                uploadQueue.append(try PendingUploads.stage(source, into: "/" + record.folder,
                                                            kind: driveKind(for: record.name), scope: scope))
                PendingUploads.save(uploadQueue, scope: scope)
                imported += 1
                SharedInbox.remove(record)
            } catch {
                // The shared copy stays; a later foreground pass retries.
                report(error)
            }
        }
        if imported > 0 {
            if isForeground && !uploadsPaused { requestUploadBackground() }
        }
        await runUploads()
    }

    private func scheduleForegroundRefresh() {
        guard client != nil, foregroundRefresh == nil else { return }
        let refreshID = UUID()
        foregroundRefreshID = refreshID
        foregroundRefresh = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.foregroundRefreshID == refreshID {
                    self.foregroundRefresh = nil
                    self.foregroundRefreshID = nil
                }
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, self.isForeground else { return }
            await self.refreshProfile()
            await self.refresh(automatically: true)
            // A request made with an invitation from another device shows up
            // when this device manager comes back to the app.
            if self.isForeground, self.identity?.household?.manager == true { self.loadDevices(automatically: true) }
        }
    }

    func refresh(automatically: Bool = false) async {
        guard !automatically || isForeground, let client else { return }
        if !automatically { foregroundRefresh?.cancel() }
        let revision = listingRevision
        let expected = identity
        refreshSequence += 1
        let sequence = refreshSequence
        func isCurrent() -> Bool {
            !Task.isCancelled && revision == listingRevision && sequence == refreshSequence && sameDevice(as: expected)
        }
        // Connectivity retries are handled by the shared request policy.
        guard isCurrent() else { return }
        Task { await refreshTrash(client, backups: false, automatically: automatically, expected: expected) }
        do {
            let listed = try await client.list()
            // A read started before a write must not bring deleted rows back.
            guard isCurrent() else { return }
            noteSeen(listed)
            objects = applyingFileChanges(to: listed)
            if let nodeID = identity?.cacheIdentity { DriveListingCache.save(listed, nodeID: nodeID) }
            if let credential = identity?.household { await FilesIntegration.shared.signalChanges(for: credential) }
            // The Files listing that already started may finish in background;
            // separate automatic backup/delivery reads wait for foreground.
            guard !automatically || isForeground else { return }
            if automatically {
                await refreshBackups(automatically: true)
                guard isCurrent() else { return }
                let deliveries = try? await client.pendingDeliveries()
                guard isCurrent() else { return }
                if let deliveries { pending = deliveries }
            } else {
                // A pulled refresh has kept its promise once Files is listed.
                // The backup listing, a walk of every saved photo, and the
                // deliveries trail behind the spinner instead of holding it.
                Task { [weak self] in
                    guard let self, self.isForeground, isCurrent() else { return }
                    await self.refreshBackups(automatically: false)
                    guard self.isForeground, isCurrent() else { return }
                    if let deliveries = try? await client.pendingDeliveries() {
                        self.pending = deliveries
                    }
                }
            }
        } catch {
            guard isCurrent(), !Self.wasCancelled(error) else { return }
            reportRefresh(error, automatically: automatically)
        }
    }

    /// Reuse the listing until another confirmed photo backup advances its
    /// saved marker. This read belongs to browsing, never the sync worker.
    func refreshBackups(automatically: Bool = false) async {
        // Only a household has separate backup storage. A key-auth identity has none, and
        // asking for it was refused with "Pair a household node..." on every refresh.
        guard !Task.isCancelled, let backupClient, let expected = identity, expected.household != nil else { return }
        if automatically {
            guard isForeground else { return }
            if backupListingRequestID != nil {
                backupListingChangePending = true
                return
            }
        } else {
            // A user refresh owns its lifetime independently of automatic UI
            // work, and is never canceled merely because the app backgrounds.
            cancelBackupChangeRefresh()
        }
        let lastSavedPhotoBackup = autoSync.lastSavedPhotoBackup
        if automatically && hasBackupListing && backupListingComplete &&
            (lastSavedPhotoBackup == nil || (listedPhotoBackup ?? "") == lastSavedPhotoBackup) {
            // Only this phone's uploads make its saved listing stale, but a chat
            // backup (WeChat, LINE) is written by another device: list again once
            // its status file is on the node, so it shows on every client.
            var weChatArrived = false
            if !hasWeChatArchive { weChatArrived = (try? await backupClient.backupObject(at: "/WeChat/status.json")) != nil }
            var lineArrived = false
            if !hasLineArchive { lineArrived = (try? await backupClient.backupObject(at: "/LINE/status.json")) != nil }
            guard weChatArrived || lineArrived,
                  !Task.isCancelled, sameDevice(as: expected), backupListingRequestID == nil else { return }
        }
        let requestID = UUID()
        backupListingRequestID = requestID
        defer {
            if backupListingRequestID == requestID {
                backupListingRequestID = nil
                scheduleBackupChangeRefresh()
            }
        }
        let revision = listingRevision
        let started = Date()
        func isCurrent() -> Bool {
            !Task.isCancelled && backupListingRequestID == requestID &&
                revision == listingRevision && sameDevice(as: expected)
        }
        Task { await refreshTrash(backupClient, backups: true, automatically: automatically, expected: expected) }
        do {
            var listed = try await backupClient.list(requireComplete: true)
            guard isCurrent() else { return }
            // Backups this phone stored while the node was listing are newer
            // than the listing, so they are kept over it. They used to make the
            // whole listing be discarded instead: on a slow node, with photos
            // uploading, a refresh then never showed another device's folder.
            let stored = backupObjects.filter {
                (observedTimes[Self.observedTimeKey($0.path, backups: true)] ?? .distantPast) >= started
            }
            if !stored.isEmpty {
                let paths = Set(stored.map(\.path))
                listed.removeAll { paths.contains($0.path) }
                listed += stored
            }
            noteSeen(listed)
            backupObjects = applyingFileChanges(to: listed, backups: true)
            hasBackupListing = true
            backupListingComplete = true
            // Capture the marker from before the request. A receipt written
            // while listing must remain visible to the next comparison.
            listedPhotoBackup = lastSavedPhotoBackup
            saveBackupListing()
        } catch {
            guard isCurrent(), !Self.wasCancelled(error) else { return }
            reportRefresh(error, automatically: automatically)
        }
    }

    /// A trash is its own listing. It used to be applied only after the folder
    /// listing beside it finished -- for backups a complete listing of every
    /// photo, discarded whenever a receipt arrived mid-read -- so Trash stayed
    /// blank until some later refresh got through. It now shows as soon as
    /// the node answers, unless a write has happened since it was asked for.
    private func refreshTrash(_ client: DriveClient, backups: Bool, automatically: Bool, expected: DeviceIdentity?) async {
        let revision = listingRevision
        func isCurrent() -> Bool { !Task.isCancelled && revision == listingRevision && sameDevice(as: expected) }
        do {
            let listed = try await client.listTrash()
            guard isCurrent() else { return }
            if backups { backupTrash = applyingTrashChanges(to: listed, backups: true) }
            else { trashed = applyingTrashChanges(to: listed, backups: false) }
        } catch {
            // As before: a Files trash failure stays quiet behind the Files
            // listing's own report; a backup trash failure is reported.
            guard backups, isCurrent() else { return }
            reportRefresh(error, automatically: automatically)
        }
    }

    private func saveBackupListing() {
        // Never persist optimistic deletions or additions that the node may
        // still refuse. The final settlement saves once all writes are done.
        guard hasBackupListing, let identity,
              !fileChanges.values.contains(where: { $0.backups }) else { return }
        DriveListingCache.save(backupObjects, nodeID: identity.cacheIdentity + ".backups",
                               lastSavedPhotoBackup: listedPhotoBackup, isComplete: backupListingComplete)
    }

    private func reportRefresh(_ error: Error, automatically: Bool) {
        guard !Task.isCancelled, !Self.wasCancelled(error) else { return }
        if error is ListingChangedError {
            // As on Android: a refresh the person did not ask for keeps the listing
            // on screen quietly; a pull says why it did not update, as a toast.
            if !automatically { showToast(phrase(error)) }
            return
        } else if automatically && Self.isConnectionFailure(error) {
            // The shared request policy already retried and checked the node.
            // Keep cached content visible; the Offline row is the only notice.
            return
        } else {
            report(error)
        }
    }

    private static func isConnectionFailure(_ error: Error) -> Bool {
        if let error = error as? HouseholdError { return error.isConnectionFailure }
        if let error = error as? LifeDriveError {
            return ["lifedrive.device.offline", "lifedrive.node.unresolved", "lifedrive.node.unreachable"].contains(error.code)
        }
        if let error = error as? HproseError {
            switch error {
            case .offline, .transport: return true
            default: return false
            }
        }
        if let error = error as? URLError {
            return [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                    .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                    .dataNotAllowed, .internationalRoamingOff].contains(error.code)
        }
        return false
    }

    /// The same choices the web client offers in its files toolbar, led by the
    /// date order it also opens on.
    enum SortOrder: String, CaseIterable, Identifiable, Codable {
        case date = "Date"
        case originalDate = "Original date"
        case name = "Name"
        case size = "Size"
        case kind = "Type"
        var id: String { rawValue }
        var title: String { self == .date ? "Modified date" : self == .originalDate ? "Date" : rawValue }
    }

    struct SortPreference: Codable, Equatable {
        var order: SortOrder
        var ascending: Bool
    }

    /// Each folder remembers its own ordering for the current identity and
    /// storage area. A folder with no saved choice keeps the established
    /// default: newest first.
    private static let sortPreferencesStoreKey = "lifedrive.files.sortPreferences.v1"
    @Published private var sortPreferences: [String: SortPreference] = {
        guard let data = UserDefaults.standard.data(forKey: sortPreferencesStoreKey),
              let stored = try? JSONDecoder().decode([String: SortPreference].self, from: data) else {
            return [:]
        }
        return stored
    }()

    private func sortPreferenceKey(for parentPath: String, area: DriveArea, deleted: Bool) -> String {
        let areaKey: String
        switch area {
        case .files: areaKey = "files"
        case .backup(let root): areaKey = "backups:\(root)"
        }
        return [identity?.cacheIdentity ?? "unpaired", areaKey, deleted ? "trash" : "folder", parentPath]
            .joined(separator: "\u{1F}")
    }

    func sortPreference(for parentPath: String, area: DriveArea = .files, deleted: Bool = false) -> SortPreference {
        sortPreferences[sortPreferenceKey(for: parentPath, area: area, deleted: deleted)]
            ?? SortPreference(order: .date, ascending: false)
    }

    func chooseSort(_ order: SortOrder, for parentPath: String, area: DriveArea = .files,
                    deleted: Bool = false) {
        let key = sortPreferenceKey(for: parentPath, area: area, deleted: deleted)
        var preference = sortPreferences[key] ?? SortPreference(order: .date, ascending: false)
        if preference.order == order { preference.ascending.toggle() }
        else { preference.order = order }
        sortPreferences[key] = preference
        if let data = try? JSONEncoder().encode(sortPreferences) {
            UserDefaults.standard.set(data, forKey: Self.sortPreferencesStoreKey)
        }
    }

    /// Leither's file listing carries no modification times, so recency is
    /// this phone's own record: the moment a path first appeared in a listing,
    /// advanced whenever one of this phone's changes lands on it. Anything
    /// never seen counts as the oldest, so a long-standing library keeps a
    /// stable name order beneath everything recent. Keys carry the storage
    /// area so the backup tree and the files tree never share a stamp.
    private static func observedTimeKey(_ path: String, backups: Bool) -> String {
        (backups ? "backups:" : "files:") + path
    }
    private static let observedTimesStoreKey = "lifedrive.observedTimes"
    private var observedTimes: [String: Date] = [:]

    private func observedTime(_ object: DriveObject) -> Date {
        observedTimes[Self.observedTimeKey(object.path, backups: object.isBackup)] ?? .distantPast
    }

    /// First-seen only: restamping a known path on every listing would
    /// reshuffle the date order each time the drive was refreshed.
    private func noteSeen(_ listed: [DriveObject]) {
        let now = Date()
        var touched = false
        for object in listed {
            let key = Self.observedTimeKey(object.path, backups: object.isBackup)
            if observedTimes[key] == nil {
                observedTimes[key] = now
                touched = true
            }
        }
        if touched { persistObservedTimes() }
    }

    /// A change of ours just landed, so its results are the newest things on
    /// the drive from this phone's point of view.
    private func noteChanged(_ objects: [DriveObject]) {
        guard !objects.isEmpty else { return }
        let now = Date()
        for object in objects {
            observedTimes[Self.observedTimeKey(object.path, backups: object.isBackup)] = now
        }
        persistObservedTimes()
    }

    private func loadObservedTimes() {
        guard observedTimes.isEmpty,
              let data = UserDefaults.standard.data(forKey: Self.observedTimesStoreKey),
              let stored = try? JSONDecoder().decode([String: Date].self, from: data) else { return }
        observedTimes = stored
    }

    private func persistObservedTimes() {
        if let data = try? JSONEncoder().encode(observedTimes) {
            UserDefaults.standard.set(data, forKey: Self.observedTimesStoreKey)
        }
    }

    /// Folders first in every order, as the web client lists them: a folder is a
    /// place rather than a thing, so sorting it among files by size reads as
    /// noise.
    func children(of parentPath: String, area: DriveArea = .files) -> [DriveObject] {
        return sortedFiles(listing(in: area).filter { $0.parentPath == parentPath && area.contains($0.path) },
                           preference: sortPreference(for: parentPath, area: area))
    }

    /// The drive listing includes every descendant, even in unopened folders.
    /// Include the slash in the prefix so /Photos never matches /Photos-old.
    func files(in parentPath: String, area: DriveArea = .files) -> [DriveObject] {
        let prefix = parentPath == "/" ? "/" : parentPath + "/"
        return listing(in: area).filter { !$0.isFolder && $0.path.hasPrefix(prefix) && area.contains($0.path) }
    }

    func searchFiles(in parentPath: String, matching query: String, area: DriveArea = .files,
                     contentMatches: Set<DriveObject> = []) -> [DriveObject] {
        sortedFiles(files(in: parentPath, area: area).filter {
            $0.displayName.localizedStandardContains(query) || contentMatches.contains($0)
        }, preference: sortPreference(for: parentPath, area: area))
    }

    func sorted(_ files: [DriveObject], in parentPath: String, area: DriveArea = .files,
                deleted: Bool = false) -> [DriveObject] {
        sortedFiles(files, preference: sortPreference(for: parentPath, area: area, deleted: deleted))
    }

    /// Search failures are summarized by the search UI, not shown as a separate
    /// preview-error alert for every unavailable file.
    func fileContentMatches(_ object: DriveObject, query: String) async throws -> Bool? {
        guard !object.isBackup, object.size <= FileContentSearch.maximumBytes else { return nil }
        let local: URL
        if let cached = await FileCache.shared.completedCopy(of: object) {
            local = cached
        } else {
            guard let remote = await fileURL(for: object) else { return nil }
            try Task.checkCancellation()
            local = try await FileCache.shared.localCopy(of: object, from: remote, nodeID: identity?.nodeID ?? "")
        }
        try Task.checkCancellation()
        return try await FileContentSearch.shared.contains(query, in: object, at: local)
    }

    /// Ascending order for the chosen key; equal keys fall back to name, in
    /// either direction, so alphabetization stays stable.
    private func ascendingOrder(_ left: DriveObject, _ right: DriveObject,
                                order: SortOrder) -> ComparisonResult {
        switch order {
        case .date, .originalDate:
            let leftTime = order == .originalDate ? (left.originalDate ?? observedTime(left)) : (left.modifiedAt ?? left.createdAt ?? observedTime(left))
            let rightTime = order == .originalDate ? (right.originalDate ?? observedTime(right)) : (right.modifiedAt ?? right.createdAt ?? observedTime(right))
            if leftTime != rightTime {
                return leftTime < rightTime ? .orderedAscending : .orderedDescending
            }
            return left.displayName.localizedStandardCompare(right.displayName)
        case .name:
            return left.displayName.localizedStandardCompare(right.displayName)
        case .size:
            if left.size != right.size {
                return left.size < right.size ? .orderedAscending : .orderedDescending
            }
            return left.displayName.localizedStandardCompare(right.displayName)
        case .kind:
            if left.kind != right.kind {
                return left.kind < right.kind ? .orderedAscending : .orderedDescending
            }
            return left.displayName.localizedStandardCompare(right.displayName)
        }
    }

    private func sortedFiles(_ files: [DriveObject], preference: SortPreference) -> [DriveObject] {
        let direction: ComparisonResult = preference.ascending ? .orderedAscending : .orderedDescending
        return files.sorted { left, right in
            if left.isFolder != right.isFolder { return left.isFolder }
            return ascendingOrder(left, right, order: preference.order) == direction
        }
    }

    /// Every folder in the drive, for the pickers that move, copy, or aim an
    /// upload link at one.
    var folderPaths: [String] { folderPaths(in: .files) }

    func folderPaths(in area: DriveArea) -> [String] {
        let root: String
        switch area {
        case .files: root = "/"
        case .backup(let path): root = path
        }
        return [root] + listing(in: area).filter {
            $0.isFolder && $0.path != root && !isChangingFile($0.path, area: area) && area.contains($0.path)
        }.map(\.path).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func fileURL(for object: DriveObject) async -> URL? {
        await client(for: object)?.fileURL(for: object.readPath, contentID: object.contentID)
    }

    /// Where to draw a cover from: the copy on this phone when there is one,
    /// and the node's generated preview otherwise. Browsing never downloads
    /// an original solely to generate a cover.
    func coverURL(for object: DriveObject) async -> URL? {
        if let local = await FileCache.shared.completedCopy(of: object) { return local }
        return await fileURL(for: object)
    }

    /// A local copy to preview, named as the file is named.
    ///
    /// QuickLook cannot be handed the node's /mm/ URL: there is no extension it
    /// can trust in a path that carries a MiMei version, so it renders every
    /// file as generic data. Downloading first and keeping the display name
    /// gives it the extension it infers the type from.
    ///
    /// Kept afterwards, by content id -- see FileCache. Opening the same photo
    /// twice used to fetch it twice, which on a household connection is the
    /// difference between instant and not.
    ///
    /// Video does not come through here at all. It streams into the same
    /// cache as it plays; see videoStream.
    func localCopy(of object: DriveObject) async -> URL? {
        // A copy already here opens at once; resolving the node's address first
        // made every reopen of a cached .md or text file wait on the network.
        if let finished = await FileCache.shared.completedCopy(of: object) { return finished }
        guard let remote = await fileURL(for: object) else {
            message = L("LifeDrive does not know where that file lives.")
            return nil
        }
        do {
            return try await FileCache.shared.localCopy(of: object, from: remote, nodeID: identity?.nodeID ?? "")
        } catch {
            if !Self.wasCancelled(error) { message = L("That file could not be read from your node.") }
            return nil
        }
    }

    /// The same copy, for a viewer already on screen that reports a failure
    /// itself: an alert raised behind a full-screen cover is never seen. A copy
    /// already here is returned without asking the node for bytes.
    func cachedCopy(of object: DriveObject, progress: (@MainActor @Sendable (Int64, Int64) -> Void)? = nil) async throws -> URL {
        if let finished = await FileCache.shared.completedCopy(of: object) { return finished }
        guard let remote = await fileURL(for: object) else {
            throw HouseholdError(L("LifeDrive does not know where that file lives."))
        }
        return try await FileCache.shared.localCopy(of: object, from: remote, nodeID: identity?.nodeID ?? "", progress: progress)
    }

    /// A stable export copy, independent of preview-cache eviction.
    func downloadCopy(of object: DriveObject) async throws -> DownloadedFile {
        guard let client = client(for: object), let expected = identity, !object.isFolder else {
            throw HouseholdError(L("Connect to your node before downloading a file."))
        }
        let copy = try await FileCache.shared.downloadCopy(of: object, client: client)
        try Task.checkCancellation()
        guard sameDevice(as: expected) else { throw CancellationError() }
        return copy
    }

    /// Where a video plays from.
    ///
    /// The node serves /mm/ with byte ranges, so AVPlayer fetches the part it is
    /// about to show and buffers ahead, rather than pulling the whole file
    /// first. A two-gigabyte film should start playing in a second, not after
    /// two gigabytes.
    ///
    /// What comes back is a stream rather than a URL because the bytes are kept
    /// as they go past -- see VideoStream. The caller must hold it for as long
    /// as the player lives.
    /// Nil when the node cannot be asked where the file lives; the player,
    /// already on screen, says so. A video already here whole plays without
    /// asking the node for bytes.
    func videoStream(for object: DriveObject) async -> VideoStream? {
        if let finished = await FileCache.shared.completedCopy(of: object) {
            return await VideoStream(object: object, finished: finished)
        }
        guard let remote = await fileURL(for: object) else { return nil }
        return await VideoStream(object: object, remote: remote, nodeID: identity?.nodeID ?? "")
    }

    // MARK: - Writing

    func createFolder(named name: String, in parentPath: String) async {
        guard let client else { return }
        await autoSync.beginUserWrite()
        defer { autoSync.endUserWrite() }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validFileName(name) else {
            message = L("That folder name cannot be used. Choose a shorter name without slashes or reserved names.")
            return
        }
        let path = (parentPath == "/" ? "" : parentPath) + "/" + name
        guard !isChangingFile(path), !isChangingFile(parentPath) else {
            message = L("Wait for the current change to finish, then try again.")
            return
        }
        guard !objects.contains(where: { $0.path == path }) else {
            message = L("An item with that name already exists here.")
            return
        }
        guard let folder = DriveObject(.map([
            "path": .string(path), "display_name": .string(name), "kind": .string("folder"),
            "parent_path": .string(parentPath), "media_type": .string("inode/directory")
        ])) else { return }
        let change = beginFileChange(FileChange(added: [folder]))
        busy = true
        defer { busy = false }
        do {
            if let saved = try await client.createFolder(named: name, in: parentPath),
               let index = objects.firstIndex(where: { $0.path == path }) {
                objects[index] = saved
            }
            finishFileChange(change, succeeded: true)
            await refresh()
        } catch {
            finishFileChange(change, succeeded: false)
            report(error)
        }
    }

    func rename(_ object: DriveObject, to name: String) async {
        await relocate([object], to: object.parentPath, named: name, copying: false, notifySuccess: false)
    }

    // MARK: - Several at once

    /// Moving, copying and trashing a selection, as the web client's selection
    /// toolbar does them.
    ///
    /// Sequential, like `upload` and for the same reason: the node commits the
    /// catalog once per mutation; sequential requests keep this batch ordered.

    func move(_ objects: [DriveObject], to parentPath: String) async {
        await relocate(objects, to: parentPath, copying: false, notifySuccess: false)
    }

    func copy(_ objects: [DriveObject], to parentPath: String) async {
        await relocate(objects, to: parentPath, copying: true, notifySuccess: true)
    }

    /// Apply the complete subtree before sending requests, then settle each
    /// selected root separately so a partial failure restores only that root.
    private func relocate(_ selection: [DriveObject], to parentPath: String, named name: String? = nil,
                          copying: Bool, notifySuccess: Bool = true) async {
        guard client != nil, !selection.isEmpty else { return }
        let sourceBackups = selection[0].isBackup
        guard selection.allSatisfy({ $0.isBackup == sourceBackups }) else { message = L("Select items from one storage area."); return }
        let targetBackups = sourceBackups && !copying
        let sourceArea: DriveArea = sourceBackups ? .backup("/") : .files
        let targetArea: DriveArea = targetBackups ? .backup("/") : .files
        let sourceListing = listing(in: sourceArea)
        let targetListing = listing(in: targetArea)
        let filesClient = client
        var planned: [(object: DriveObject, name: String, change: FileChange)] = []
        var destinations: Set<String> = []
        for object in selectedRoots(selection) {
            let newName = (name ?? object.displayName).trimmingCharacters(in: .whitespacesAndNewlines)
            guard validFileName(newName) else {
                message = L("That name cannot be used. Choose a shorter name without slashes or reserved names.")
                return
            }
            let destination = (parentPath == "/" ? "" : parentPath) + "/" + newName
            if !copying && destination == object.path { continue }
            guard sourceBackups != targetBackups || (parentPath != object.path && !parentPath.hasPrefix(object.path + "/")) else {
                message = L("A folder cannot be placed inside itself.")
                return
            }
            guard !isChangingFile(object.path, area: sourceArea), !isChangingFile(parentPath, area: targetArea), !isChangingFile(destination, area: targetArea),
                  !fileChanges.values.filter({ $0.backups == sourceBackups }).contains(where: { change in
                      change.added.contains { $0.path.hasPrefix(object.path + "/") } ||
                      change.removedRoots.union(change.lockedRoots).contains { $0.hasPrefix(object.path + "/") }
                  }) else {
                message = L("Wait for the current change to finish, then try again.")
                return
            }
            guard !targetListing.contains(where: { $0.path == destination }), destinations.insert(destination).inserted else {
                message = L("An item with that name already exists in the destination folder.")
                return
            }
            let subtree = sourceListing.filter { $0.path == object.path || $0.path.hasPrefix(object.path + "/") }
            guard subtree.contains(where: { $0.path == object.path }) else {
                message = L("That item is no longer here. Refresh the folder and try again.")
                return
            }
            let added = subtree.map {
                var moved = DriveObject(relocating: $0, to: destination + String($0.path.dropFirst(object.path.count)))
                moved.storageArea = targetBackups ? "backups" : "files"
                return moved
            }
            planned.append((object, newName, FileChange(backups: targetBackups, added: added, removed: copying ? [] : subtree,
                                                       removedRoots: copying ? [] : [object.path])))
        }
        let names = Dictionary(uniqueKeysWithValues: planned.map { ($0.object.path, $0.name) })
        var changes: [String: UUID] = [:]
        var sourceChanges: [String: UUID] = [:]
        for item in planned { changes[item.object.path] = beginFileChange(item.change) }
        if copying {
            for item in planned {
                sourceChanges[item.object.path] = beginFileChange(FileChange(backups: sourceBackups, lockedRoots: [item.object.path]))
            }
        }
        // A copy already runs inside Copy to Files' own background session.
        await batch(planned.map(\.object), done: copying ? (sourceBackups ? L("copied to Files") : L("copied")) : L("moved"), notifySuccess: notifySuccess, blocksInterface: !copying,
                    background: copying ? nil : L("Move items"), reportedBy: copying ? copyBackground : nil,
                    settled: { object, succeeded in
            if let change = changes[object.path] { self.finishFileChange(change, succeeded: succeeded) }
            if let change = sourceChanges[object.path] { self.finishFileChange(change, succeeded: succeeded) }
        }) { client, object in
            let newName = names[object.path] ?? object.displayName
            if copying && sourceBackups {
                guard let filesClient else { throw CancellationError() }
                try await filesClient.copyBackupToFiles(object.path, to: parentPath, named: newName)
            } else if copying { try await client.copy(object.path, to: parentPath, named: newName) }
            else { try await client.move(object.path, to: parentPath, named: newName) }
        }
    }

    func trash(_ objects: [DriveObject], optimistic: ((DriveObject) -> Void)? = nil,
               settled: ((DriveObject, Bool) -> Void)? = nil) async {
        guard client != nil else { return }
        guard let first = objects.first else { return }
        let backups = first.isBackup
        guard objects.allSatisfy({ $0.isBackup == backups }) else { message = L("Select items from one storage area."); return }
        let area: DriveArea = backups ? .backup("/") : .files
        // Trashing a parent already trashes its descendants. Send each root
        // once, and retain its own rollback even if the final refresh fails.
        let roots = selectedRoots(objects)
        guard !roots.contains(where: { object in
            isChangingFile(object.path, area: area) || fileChanges.values.filter({ $0.backups == backups }).contains { change in
                change.added.contains { $0.path.hasPrefix(object.path + "/") } ||
                change.removedRoots.union(change.lockedRoots).contains { $0.hasPrefix(object.path + "/") }
            }
        }) else {
            message = L("Wait for the current change to finish, then try again.")
            return
        }
        var changes: [String: UUID] = [:]
        for object in roots {
            changes[object.path] = beginTrash(object)
            optimistic?(object)
        }
        await batch(roots, done: L("moved to Trash"), notifySuccess: false, background: L("Move to Trash"), settled: { object, succeeded in
            if let change = changes[object.path] { self.finishFileChange(change, succeeded: succeeded) }
            settled?(object, succeeded)
        }) { try await $0.trash($1.path) }
    }

    /// Runs one change over a selection and says what actually landed.
    ///
    /// Optimistic callers settle each item separately, including rollback on
    /// refusal; this must not depend on a second network call succeeding.
    /// A batch also needs a count --
    /// half a selection succeeding is the case worth reporting, and a silent
    /// partial failure would leave someone believing the rest went too.
    ///
    /// With a `background` title, a change to more than one item holds an iOS 26
    /// continued-processing session, so it keeps going after the app leaves the
    /// screen. The system Stop button or expiry ends it between items; those not
    /// reached settle as refused and the count below reports them.
    ///
    /// When iOS shows its own progress item for the work (this session, or a
    /// caller's in `reportedBy`), that item reports the result: the app adds
    /// a notice only for a failure.
    private func batch(_ objects: [DriveObject], done verb: String,
                       notifySuccess: Bool = true, blocksInterface: Bool = true, background: String? = nil,
                       reportedBy: ContinuedTransferExecution? = nil,
                       settled: ((DriveObject, Bool) -> Void)? = nil,
                       _ body: @Sendable (DriveClient, DriveObject) async throws -> Void) async {
        guard client != nil, !objects.isEmpty, let expected = identity else { return }
        await autoSync.beginUserWrite()
        defer { autoSync.endUserWrite() }
        guard sameDevice(as: expected) else { return }
        if blocksInterface { busy = true }
        defer { if blocksInterface { busy = false } }
        listingRevision += 1
        var completed = 0
        var refusal: Error?
        let session = objects.count > 1 ? background.map { ContinuedTransferExecution(.changes($0)) } : nil
        var stopped = false
        session?.didExpire = { stopped = true }
        _ = session?.request()
        defer { session?.finish(success: completed == objects.count) }
        for object in objects {
            if Task.isCancelled || stopped { settled?(object, false); continue }
            guard sameDevice(as: expected) else { return }
            do {
                guard let scopedClient = self.client(for: object) else { throw CancellationError() }
                try await body(scopedClient, object)
                guard sameDevice(as: expected) else { return }
                completed += 1
                settled?(object, true)
                if let background { session?.update(fraction: Double(completed) / Double(objects.count), message: background) }
            } catch {
                guard sameDevice(as: expected) else { return }
                settled?(object, false)
                refusal = error
            }
        }
        // The changes are made; the refresh below needs no background session.
        let reportedBySystem = session?.isGranted == true || reportedBy?.isGranted == true
        session?.finish(success: completed == objects.count)
        listingRevision += 1
        await refresh()
        guard sameDevice(as: expected) else { return }
        if completed == objects.count {
            if notifySuccess && !reportedBySystem { showToast("\(completed) item\(completed == 1 ? "" : "s") \(verb).") }
        } else if completed == 0, let refusal {
            report(refusal)
        } else if !(refusal.map(offlineExplains) ?? false) {
            message = L("{0} of {1} items {2}. Your node refused the rest.", completed, objects.count, verb)
        }
    }

    /// The row goes when it is asked for, not when the node confirms.
    ///
    /// A trash is an RPC and a full re-list away from being visible, which on a
    /// household connection is long enough to read as nothing having happened
    /// and to invite a second tap. A refusal restores just the affected rows
    /// and explains why; a refresh confirms the resulting listing.
    ///
    /// A folder takes its contents with it. They are held flat in `objects`, so
    /// leaving them would keep the folder's children in the pickers that list
    /// every folder, pointing inside something no longer there.
    func trash(_ object: DriveObject, optimistic: ((DriveObject) -> Void)? = nil,
               settled: ((DriveObject, Bool) -> Void)? = nil) async {
        await trash([object], optimistic: optimistic, settled: settled)
    }

    func restore(_ object: DriveObject) async {
        await restore([object])
    }

    /// Each item goes back to its original location with its own rollback, as
    /// a selection is trashed. One whose location is taken or still changing
    /// stays in the trash; the rest of the selection is still restored.
    func restore(_ objects: [DriveObject]) async {
        var blocked = false
        var restorable: [DriveObject] = []
        var changes: [String: UUID] = [:]
        for object in objects where object.trashPath != nil {
            let original = object.originalPath ?? object.path
            let area: DriveArea = object.isBackup ? .backup("/") : .files
            guard !isChangingFile(original, area: area), !listing(in: area).contains(where: { $0.path == original }) else {
                blocked = true
                continue
            }
            let restored = DriveObject(relocating: object, to: original, clearTrash: true)
            changes[object.id] = beginFileChange(FileChange(backups: object.isBackup, added: [restored], trashRemoved: [object]))
            restorable.append(object)
        }
        if blocked { message = L("An item already exists or is changing at the original location.") }
        await batch(restorable, done: "restored", background: L("Restore"), settled: { object, succeeded in
            if let change = changes[object.id] { self.finishFileChange(change, succeeded: succeeded) }
        }) { client, object in
            let parent = ((object.originalPath ?? object.path) as NSString).deletingLastPathComponent
            try await client.restore(object.trashPath!, to: parent.isEmpty ? "/" : parent, named: object.displayName)
        }
    }

    /// Emptying one thing out of the trash, on the same terms as trashing it.
    func purge(_ object: DriveObject) async {
        guard let trashPath = object.trashPath else { return }
        let change = beginFileChange(FileChange(backups: object.isBackup, trashRemoved: [object]))
        await batch([object], done: "deleted", notifySuccess: false, settled: { _, succeeded in
            self.finishFileChange(change, succeeded: succeeded)
        }) { client, _ in try await client.purge(trashPath) }
    }

    /// Delete only the items covered by the confirmation, from one container.
    /// Items trashed afterwards are not part of this snapshot.
    ///
    /// The rows go when asked for, as one item's `purge` does. Each keeps its own
    /// rollback, so a refusal, or a stop before the node was asked, returns only
    /// the rows that are still there.
    func emptyTrash(_ confirmed: [DriveObject], backups: Bool) async {
        guard !busy, let expected = identity,
              let scopedClient = backups ? backupClient : client,
              !confirmed.isEmpty,
              confirmed.allSatisfy({ $0.isBackup == backups && $0.trashPath != nil }) else { return }
        busy = true
        defer { busy = false }
        let changes = confirmed.map { beginFileChange(FileChange(backups: backups, trashRemoved: [$0])) }
        await autoSync.beginUserWrite()
        defer { autoSync.endUserWrite() }
        listingRevision += 1
        var completed = 0
        var failure: Error?
        var refusedAsCancelled = false
        trashBackgroundStopped = false
        _ = trashBackground.request()
        defer { trashBackground.finish(success: completed == confirmed.count) }
        for (object, change) in zip(confirmed, changes) {
            // Leaving this device clears every pending change with its listings.
            guard sameDevice(as: expected) else { return }
            if refusedAsCancelled || Task.isCancelled || trashBackgroundStopped {
                finishFileChange(change, succeeded: false)
                continue
            }
            do {
                try await scopedClient.purge(object.trashPath!)
                completed += 1
                trashBackground.update(fraction: Double(completed) / Double(confirmed.count),
                                       message: L("Deleting items from Trash…"))
                guard sameDevice(as: expected) else { return }
                finishFileChange(change, succeeded: true)
            } catch {
                guard sameDevice(as: expected) else { return }
                failure = error
                refusedAsCancelled = Self.wasCancelled(error)
                finishFileChange(change, succeeded: false)
            }
        }
        // The deletions are done; the refresh below needs no background session.
        let reportedBySystem = trashBackground.isGranted
        trashBackground.finish(success: completed == confirmed.count)
        guard sameDevice(as: expected) else { return }
        listingRevision += 1
        await refresh()
        guard sameDevice(as: expected) else { return }
        if completed == confirmed.count {
            if !reportedBySystem { showToast(L("Deleted {0} item{1} from {2}.", completed, completed == 1 ? "" : "s", backups ? L("Backup Trash") : L("Files Trash"))) }
        } else if !(failure.map(offlineExplains) ?? false) {
            message = L("Deleted {0} of {1} items. The remaining items were not confirmed deleted.", completed, confirmed.count)
                + (failure.map { " " + phrase($0) } ?? "")
        }
    }

    /// Uploads the files a picker handed over, one at a time.
    ///
    /// Sequential on purpose: the node stages each upload into its own MiMei and
    /// commits the drive tree per file, so sending three at once would have
    /// three commits racing for the same tree.
    func upload(_ urls: [URL], into parentPath: String) async {
        guard let scope = identity?.cacheIdentity, client != nil else { return }
        // Staged before anything is sent, while the picked file is readable: a
        // photo from the library is a temporary copy the caller deletes on the
        // way out, and a Files pick closes its security scope.
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                uploadQueue.append(try PendingUploads.stage(url, into: parentPath,
                                                            kind: driveKind(for: url.lastPathComponent), scope: scope))
            } catch {
                report(error)
            }
        }
        PendingUploads.save(uploadQueue, scope: scope)
        if !uploadQueue.isEmpty {
            uploadsPaused = false
            PendingUploads.setPaused(false, scope: scope)
            requestUploadBackground()
        }
        await runUploads()
    }

    private func requestUploadBackground() {
        guard isForeground, !uploadQueue.isEmpty, !uploadsPaused, !uploadBackground.isRequested else { return }
        uploadSessionProgress = Dictionary(uniqueKeysWithValues: uploadQueue.map { ($0.id, 0) })
        _ = uploadBackground.request()
        uploadBackgroundRequested = uploadBackground.isRequested
    }

    func resumeUploads() {
        guard let scope = identity?.cacheIdentity else { return }
        if !uploadsPaused, let uploadWorker, !uploadWorker.isCancelled {
            requestUploadBackground()
            return
        }
        Task {
            // Let a cancelled pass relinquish its file handle and checkpoint
            // before a new pass asks the node for the confirmed offset.
            await uploadWorker?.value
            guard identity?.cacheIdentity == scope, isForeground else { return }
            uploadsPaused = false
            PendingUploads.setPaused(false, scope: scope)
            requestUploadBackground()
            await runUploads()
        }
    }

    private func updateUploadBackground(_ id: UUID, fraction: Double, message: String) {
        guard uploadBackground.isRequested else { return }
        for job in uploadQueue where uploadSessionProgress[job.id] == nil { uploadSessionProgress[job.id] = 0 }
        uploadSessionProgress[id] = fraction
        let overall = uploadSessionProgress.values.reduce(0, +) / Double(max(1, uploadSessionProgress.count))
        uploadBackground.update(fraction: overall, message: message)
    }

    /// The main actor serializes Cancel with the final-save transition.
    func cancelUploads() {
        guard let scope = identity?.cacheIdentity else { return }
        // Mark the whole cancellable set before yielding, so the worker cannot
        // advance to another selected file while the first abort is in flight.
        for index in uploadQueue.indices where !savingUploads.contains(uploadQueue[index].id) {
            uploadQueue[index].cancellationRequested = true
            transfers[uploadQueue[index].id] = nil
        }
        PendingUploads.save(uploadQueue, scope: scope)
        if let activeUpload, !savingUploads.contains(activeUpload.id) { activeUpload.task.cancel() }
        if !savingUploads.isEmpty {
            message = L("Files already being saved on the node cannot be cancelled.")
        }
        Task { await runUploads() }
    }

    func cancelUpload(_ id: UUID) {
        guard let scope = identity?.cacheIdentity,
              let index = uploadQueue.firstIndex(where: { $0.id == id }) else { return }
        guard !savingUploads.contains(id) else {
            message = L("This file has already finished uploading. It may still be saving on the server, so it could not be cancelled.")
            return
        }
        uploadQueue[index].cancellationRequested = true
        PendingUploads.save(uploadQueue, scope: scope)
        transfers[id] = nil
        if activeUpload?.id == id { activeUpload?.task.cancel() }
        Task { await runUploads() }
    }

    private func beginUploadSave(_ id: UUID, scope: String, generation: UInt64) throws {
        try Task.checkCancellation()
        guard scope == identity?.cacheIdentity, generation == contentGeneration,
              let index = uploadQueue.firstIndex(where: { $0.id == id }),
              uploadQueue[index].cancellationRequested != true else { throw CancellationError() }
        savingUploads.insert(id)
        updateUploadBackground(id, fraction: 0.95, message: L("Saving {0}. Upload is complete.", uploadQueue[index].name))
        uploadQueue[index].completionRequested = true
        PendingUploads.save(uploadQueue, scope: scope)
    }

    private func resolveUploadCancellation(_ job: PendingUpload, client: DriveClient, scope: String) async {
        let result: UploadCancellationResult
        if let checkpoint = job.checkpoint {
            result = await client.abortUpload(checkpoint, completionRequested: job.completionRequested ?? true)
        } else {
            result = job.completionRequested == true ? .saving : .cancelled
        }
        guard scope == identity?.cacheIdentity else { return }
        switch result {
        case .cancelled:
            finishUpload(job, scope: scope)
            uploadSessionProgress.removeValue(forKey: job.id)
        case .saving:
            finishUpload(job, scope: scope)
            uploadSessionProgress.removeValue(forKey: job.id)
            message = L("This file has already finished uploading. It may still be saving on the server, so it could not be cancelled.")
        case .pending:
            message = L("Cancellation pending. It will retry when you reopen the app.")
            break // Keep the cancellation marker and handle for foreground retry.
        }
    }

    /// One worker at a time. A caller arriving while it runs waits for it; the
    /// worker reads the queue as it goes, so the new files are sent too.
    private func runUploads() async {
        if let uploadWorker {
            await uploadWorker.value
            // The grant can arrive while an ungranted foreground pass is
            // unwinding. Start again only if there is still execution time.
            guard self.uploadWorker == nil else { return }
        }
        guard !Task.isCancelled, client != nil, !uploadQueue.isEmpty, isForeground || uploadBackground.isGranted,
              !uploadsPaused || uploadQueue.contains(where: { $0.cancellationRequested == true }) else { return }
        let worker = Task { [weak self] in
            guard let self else { return }
            await self.drainUploads()
            self.uploadWorker = nil
            // A grant delivered while the foreground pass was cancelling
            // belongs to its successor. Keep it until that pass can run.
            let handingOff = Task.isCancelled && !self.uploadsPaused && !self.uploadQueue.isEmpty
                && self.uploadBackground.isRequested
            if !handingOff && (self.uploadBackground.isGranted || self.isForeground) {
                self.uploadBackground.finish(success: self.uploadQueue.isEmpty)
                self.uploadBackgroundRequested = false
            }
        }
        uploadWorker = worker
        await worker.value
    }

    /// Sends queued files one at a time.
    ///
    /// Sequential on purpose: the node stages each upload into its own MiMei and
    /// commits the drive tree per file, so sending three at once would have
    /// three commits racing for the same tree.
    private func drainUploads() async {
        guard let client, let scope = identity?.cacheIdentity, !uploadQueue.isEmpty else { return }
        await autoSync.beginUserWrite()
        defer { autoSync.endUserWrite() }
        let expectedGeneration = contentGeneration
        var committed = false
        var attemptedCancellations: Set<UUID> = []
        while let job = uploadQueue.first(where: { !attemptedCancellations.contains($0.id) && (!uploadsPaused || $0.cancellationRequested == true) }),
              !Task.isCancelled, scope == identity?.cacheIdentity, expectedGeneration == contentGeneration,
              isForeground || uploadBackground.isGranted {
            if job.cancellationRequested == true {
                attemptedCancellations.insert(job.id)
                await resolveUploadCancellation(job, client: client, scope: scope)
                committed = true
                continue
            }
            let file = PendingUploads.stagedFile(job, scope: scope)
            guard FileManager.default.fileExists(atPath: file.path) else {
                finishUpload(job, scope: scope)
                continue
            }
            transfers[job.id] = 0
            updateUploadBackground(job.id, fraction: 0, message: L("Uploading {0} · {1}%", job.name, 0))
            defer {
                transfers[job.id] = nil
                activeUpload = nil
                savingUploads.remove(job.id)
            }
            let transfer = Task { [weak self] in
                try await client.upload(
                    file, into: job.parentPath, kind: job.kind, resuming: job.checkpoint,
                    checkpoint: { [weak self] checkpoint in
                        await self?.saveUploadCheckpoint(checkpoint, for: job.id, scope: scope, generation: expectedGeneration)
                    },
                    confirmedProgress: { [weak self] done, total in
                        await self?.confirmedUploadProgress(job.id, name: job.name, done: done, total: total,
                                                            scope: scope, generation: expectedGeneration)
                    },
                    beforeComplete: { [weak self] in
                        guard let self else { throw CancellationError() }
                        try await self.beginUploadSave(job.id, scope: scope, generation: expectedGeneration)
                    },
                    progress: { [weak self] fraction in
                        Task { @MainActor [weak self] in
                            guard let self, self.contentGeneration == expectedGeneration,
                                  self.activeUpload?.id == job.id,
                                  self.uploadQueue.contains(where: { $0.id == job.id && $0.cancellationRequested != true }) else { return }
                            self.transfers[job.id] = fraction
                        }
                    })
            }
            activeUpload = (job.id, transfer)
            do {
                let stored = try await withTaskCancellationHandler {
                    try await transfer.value
                } onCancel: {
                    transfer.cancel()
                }
                guard expectedGeneration == contentGeneration, !Task.isCancelled else { break }
                if let stored {
                    if ["image", "video"].contains(stored.previewKind) {
                        await ThumbnailStore.shared.enqueueLocalPreview(for: stored, source: file)
                    } else {
                        await FileCache.shared.adopt(file, as: stored)
                    }
                    guard expectedGeneration == contentGeneration, !Task.isCancelled else { break }
                    // The node already described what it committed, so the row
                    // does not have to wait behind a three-call refresh to
                    // exist. The refresh after the loop is what the listing
                    // settles to; this is just what it shows meanwhile.
                    objects.removeAll { $0.path == stored.path }
                    objects.append(stored)
                    noteChanged([stored])
                    committed = true
                }
                finishUpload(job, scope: scope)
                updateUploadBackground(job.id, fraction: 1, message: L("Upload complete"))
            } catch {
                if scope == identity?.cacheIdentity,
                   let cancelled = uploadQueue.first(where: { $0.id == job.id && $0.cancellationRequested == true }) {
                    attemptedCancellations.insert(job.id)
                    // The per-file task has unwound; this worker is not cancelled.
                    await resolveUploadCancellation(cancelled, client: client, scope: scope)
                    committed = true
                    continue
                }
                if Self.isConnectionFailure(error) || Self.wasCancelled(error) || !isForeground {
                    // Interrupted, not refused: the job and its checkpoint stay,
                    // and the upload continues when the app is back in front.
                    break
                }
                report(error)
                break // Keep unsent bytes and the job until the user retries or removes it.
            }
        }
        if committed { await refresh(automatically: true) }
    }

    private func confirmedUploadProgress(_ id: UUID, name: String, done: Int64, total: Int64, scope: String, generation: UInt64) {
        guard scope == identity?.cacheIdentity, generation == contentGeneration,
              activeUpload?.id == id, !Task.isCancelled else { return }
        let fraction = Double(done) / Double(max(1, total))
        updateUploadBackground(id, fraction: fraction * 0.95,
                               message: L("Uploading {0} · {1}%", name, Int(fraction * 100)))
    }

    private func saveUploadCheckpoint(_ checkpoint: UploadCheckpoint?, for id: UUID, scope: String, generation: UInt64) {
        guard generation == contentGeneration else { return }
        guard scope == identity?.cacheIdentity else { return }
        // A cancellation marker keeps this record alive for a late begin reply.
        guard let index = uploadQueue.firstIndex(where: { $0.id == id }) else { return }
        uploadQueue[index].checkpointGeneration = generation
        uploadQueue[index].checkpoint = checkpoint
        PendingUploads.save(uploadQueue, scope: scope)
    }

    private func finishUpload(_ job: PendingUpload, scope: String) {
        uploadQueue.removeAll { $0.id == job.id }
        PendingUploads.save(uploadQueue, scope: scope)
        PendingUploads.discard(job, scope: scope)
    }

    // MARK: - Receiving

    /// A file another app handed over through the system Open-In list. iOS
    /// copies it into this app's Inbox and opens LifeDrive, so the file joins
    /// the share inbox and uploads like any share. Unlike the share sheet,
    /// this flow never names the sending app, so the folder is the generic
    /// one.
    func openedDocument(at url: URL) {
        do {
            _ = try SharedInbox.receive(url, folder: SharedInbox.folderName(hostBundleID: nil))
        } catch {
            showToast(L("LifeDrive could not save the opened file: {0}", error.localizedDescription))
            return
        }
        // The Inbox copy is this app's to clean once the shared one exists.
        try? FileManager.default.removeItem(at: url)
        guard identity != nil else {
            showToast(L("Saved. It uploads once this phone is paired."))
            return
        }
        importSharedInbox()
    }

    // MARK: - Sharing

    func loadShares(automatically: Bool = false) async {
        guard let client else { return }
        let expected = identity
        do {
            let loaded = try await client.shares()
            guard expected == identity else { return }
            shares = loaded
            sharesCheckedAt = Date()
        } catch {
            if expected == identity { reportRefresh(error, automatically: automatically) }
        }
    }

    /// The node imports directly from SMB into the private Files catalog.
    func copyNetworkToFiles(_ target: NetworkShareTarget, to parent: String, named name: String,
                            progress: (String, Int64, Int64) -> Void) async throws {
        guard let client else { throw HouseholdError(L("Connect to your node first.")) }
        let expected = identity
        let generation = contentGeneration
        func current() throws {
            try Task.checkCancellation()
            guard identity == expected, contentGeneration == generation else {
                throw HouseholdError(L("The drive changed. Refresh it before retrying; local files are preserved."))
            }
        }
        func call(_ op: String, _ values: [String: String] = [:]) async throws -> [String: HproseValue] {
            try current()
            var values = values
            values["operation_id"] = UUID().uuidString
            let result = try await client.householdCall(op, values)
            try current()
            return result
        }
        let capabilities = try await call("network.list")
        guard capabilities["import_to_files"]?.boolValue == true else {
            throw HouseholdError(L("Upgrade this node before copying files from a network drive."))
        }
        if capabilities["import_folder"]?.boolValue == true {
            // The node plans and copies the whole tree itself. The phone's own
            // write pause and background session do not apply: nothing about
            // this copy runs on the phone.
            try await runNodeFolderImport(client, target: target, to: parent, named: name, progress: progress)
            return
        }
        await autoSync.beginUserWrite()
        defer { autoSync.endUserWrite() }
        var occupied = Set(try await client.list(requireComplete: true).map(\.path))
        try current()
        // List the whole tree first, then copy it. Progress then covers every
        // byte of the copy and rises file after file: iOS ends a background
        // (continued processing) task whose progress stops advancing, and a
        // per-file fraction fell back to 0 for each new file.
        struct Step { let entry: NetworkEntry; let parent: String; let name: String }
        var steps: [Step] = []
        var visited = Set<String>()
        func plan(_ entry: NetworkEntry, into parent: String, name: String, depth: Int) async throws {
            try current()
            guard depth <= 128, !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\") else {
                throw HouseholdError(L("Invalid file name"))
            }
            let destination = (parent == "/" ? "" : parent) + "/" + name
            guard occupied.insert(destination).inserted else {
                throw HouseholdError(L("An item with that name already exists in the destination folder."))
            }
            steps.append(Step(entry: entry, parent: parent, name: name))
            guard entry.folder else { return }
            guard visited.insert(entry.path).inserted else { throw HouseholdError("Repeated network folder") }
            let listing = try await call("network.browse", ["id": target.drive.id, "path": entry.path])
            guard let rows = listing["entries"]?.listValue else { throw HouseholdError(L("The node refused this request.")) }
            for row in rows {
                let child = NetworkEntry(row)
                guard (child.path as NSString).deletingLastPathComponent == entry.path else { throw HouseholdError("Invalid network path") }
                try await plan(child, into: destination, name: child.name, depth: depth + 1)
            }
        }
        // Each file counts at least one unit, so empty files still advance progress.
        func weight(_ entry: NetworkEntry) -> Int64 { max(entry.size, 1) }
        func copy(_ step: Step, done: Int64, total: Int64) async throws {
            let entry = step.entry
            if entry.folder {
                try await client.createNetworkCopyFolder(named: step.name, in: step.parent)
                try current()
                return
            }
            progress(entry.name, done, total)
            let begun = try await call("network.import", ["id": target.drive.id, "path": entry.path, "version": entry.version,
                "size": String(entry.size), "destination_parent": step.parent, "name": step.name])
            guard let uploadID = begun["upload_id"]?.stringValue, !uploadID.isEmpty else {
                throw HouseholdError(L("The node refused this request."))
            }
            do {
                while true {
                    let result = try await call("network.import_step", ["upload_id": uploadID])
                    progress(entry.name, done + min(entry.size, max(0, result["next_offset"]?.intValue ?? 0)), total)
                    if result["storage_state"]?.stringValue == "committed",
                       let cid = result["object"]?.mapValue?["content_id"]?.stringValue, !cid.isEmpty { break }
                    if result["storage_state"]?.stringValue != "receiving" { try await Task.sleep(for: .seconds(1)) }
                }
            } catch {
                if identity == expected, contentGeneration == generation {
                    _ = try? await client.householdCall("upload_abort", ["upload_id": uploadID])
                }
                throw error
            }
        }
        do {
            try await plan(target.entry, into: parent, name: name, depth: 0)
            let total = max(1, steps.filter { !$0.entry.folder }.reduce(Int64(0)) { $0 + weight($1.entry) })
            var done: Int64 = 0
            for step in steps {
                try await copy(step, done: done, total: total)
                if !step.entry.folder { done += weight(step.entry); progress(step.entry.name, done, total) }
            }
            await refresh()
            if !copyBackground.isGranted { showToast(L("Copied to {0}", parent)) }
        } catch {
            if identity == expected, contentGeneration == generation { await refresh() }
            throw error
        }
    }

    func createShare(object: DriveObject?, path: String, kind: String, expires: Date?,
                     maxViewers: Int, password: String, maxBytes: Int64, autoApprove: Bool = false, network: NetworkShareTarget? = nil) async throws -> ShareRecord {
        let shareClient: DriveClient?
        if let object { shareClient = client(for: object) }
        else { shareClient = client }
        guard let scopedClient = shareClient else {
            throw HouseholdError(L("Connect to your node before creating a share link."))
        }
        let expected = identity
        guard let created = try await scopedClient.createShare(path: network?.entry.path ?? path, kind: network.map { $0.entry.folder ? "folder" : "file" } ?? kind, expires: expires,
            maxViewers: maxViewers, password: password, maxBytes: maxBytes, autoApprove: autoApprove, networkDriveID: network?.drive.id) else {
            throw HouseholdError(L("The node did not confirm that the share link was created."))
        }
        guard expected == identity else { throw CancellationError() }
        shares.removeAll { $0.token == created.token }
        shares.insert(created, at: 0)
        return created
    }

    func revokeShare(_ share: ShareRecord) async {
        guard let client else { return }
        let expected = identity
        busy = true
        defer { busy = false }
        do {
            try await client.revokeShare(share.token)
            guard expected == identity else { return }
            shares.removeAll { $0.token == share.token }
            let loaded = try await client.shares()
            guard expected == identity else { return }
            shares = loaded
            guard !loaded.contains(where: { $0.token == share.token }) else {
                throw HouseholdError(L("The link could not be revoked."))
            }
        } catch {
            if expected == identity { report(error) }
        }
    }

    /// The link a recipient opens. It is built here rather than by the node
    /// because the node answers about tokens, not about where the web client
    /// happens to be served.
    /// Where this phone is talking to its node, when it knows.
    func nodeAddress() async -> URL? {
        await client?.nodeURL()
    }

    func shareLink(for share: ShareRecord) async -> String {
        // Upload links use the same public link as shares: it opens the sender's
        // node in a browser, whose share page offers the upload form.
        if let nodeID = identity?.nodeID {
            return SharedFileLink.shareURL(token: share.token, nodeID: nodeID).absoluteString
        }
        guard let node = await client?.nodeURL() else { return "" }
        return "\(node.absoluteString)/#\(share.isUploadLink ? "send" : "share")=\(share.token)"
    }

    // MARK: - Confirming what was sent

    /// Accepting files it into the folder the link named; a delivery whose link
    /// is gone needs the owner to name one, which the screen asks for.
    func acceptDelivery(_ delivery: PendingDelivery, destination: String = "") async {
        await mutate { try await $0.acceptDelivery(delivery.pendingPath, destinationParent: destination) }
    }

    /// Keeps every delivery whose link still names a folder, one after another. One the node
    /// refuses, and one whose link is gone, stays waiting for the owner to decide.
    /// Each approval has the node save a file, so many can take a while: like a
    /// selection change, they hold a background session (iOS 26) and stop
    /// between files if iOS or the user ends it.
    func acceptAllDeliveries() async {
        let waiting = pending.filter { !$0.destination.isEmpty }
        guard let client, !waiting.isEmpty else { return }
        await autoSync.beginUserWrite()
        defer { autoSync.endUserWrite() }
        busy = true
        defer { busy = false }
        let session = waiting.count > 1 ? ContinuedTransferExecution(.changes(L("Approve all"))) : nil
        var stopped = false
        session?.didExpire = { stopped = true }
        _ = session?.request()
        listingRevision += 1
        var handled = 0
        for delivery in waiting where !stopped && !Task.isCancelled {
            _ = try? await client.acceptDelivery(delivery.pendingPath)
            handled += 1
            session?.update(fraction: Double(handled) / Double(waiting.count), message: L("Approve all"))
        }
        session?.finish(success: handled == waiting.count)
        listingRevision += 1
        await refresh()
    }

    /// Rejecting deletes rather than trashing: the trash is for things the owner
    /// once had, and this is a thing the owner has just declined to have.
    func rejectDelivery(_ delivery: PendingDelivery) async {
        await mutate { try await $0.rejectDelivery(delivery.pendingPath) }
    }

    // MARK: - Signing a browser in

    /// The result of one scan. Typed rather than a string, because the screen
    /// has to tell success from failure at a glance: when both were only text
    /// over a live camera preview, a scan that had worked read as a stall.
    enum QRLoginOutcome {
        case sent
        case failed(String)
    }

    func depositQRLogin(_ scanned: String) async -> QRLoginOutcome {
        guard let client, let identity else { return .failed(L("This phone is not holding a LifeDrive identity.")) }
        do {
            let request = try QRLoginEnvelope.parse(scanned)
            try await client.depositQRLogin(for: request, identity: identity)
            return .sent
        } catch let error as QRLoginEnvelope.Failure {
            return .failed(error.localizedDescription)
        } catch {
            return .failed(phrase(error))
        }
    }

    // MARK: - Settings

    private func cancelDevicesLoad() {
        devicesRequestID = nil
        devicesTask?.cancel()
        devicesTask = nil
        devicesLoading = false
    }

    private func saveNodeInfo() {
        guard let identity else { return }
        var snapshot = NodeInfoSnapshot()
        snapshot.storage = storage
        snapshot.profile = profile
        snapshot.version = serverVersion
        snapshot.nodeName = nodeName
        // A concurrent Settings refresh must not persist an unconfirmed rename.
        snapshot.devices = renamingDevices.isEmpty
            ? NodeInfoSnapshot.displayRows(devices) : NodeInfoCache.load(for: identity).devices
        snapshot.members = NodeInfoSnapshot.displayRows(members)
        NodeInfoCache.save(snapshot, for: identity)
    }

    private enum SettingsPart: CaseIterable, Sendable { case profile, deviceName, version }

    /// Own the load independently of SwiftUI rebuilding or removing Settings.
    func loadSettings(automatically: Bool = false) {
        guard let client, let expected = identity else { return }
        loadStorage(client: client, expected: expected, automatically: automatically)
        guard settingsTask == nil else { return }
        let request = UUID()
        let revision = deviceNameRevision
        settingsRequestID = request
        settingsLoading = true
        settingsTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                for part in SettingsPart.allCases {
                    group.addTask { @MainActor in
                        await self.loadSettingsPart(part, client: client, expected: expected,
                                                    request: request, revision: revision, automatically: automatically)
                    }
                }
            }
            guard self.settingsRequestID == request else { return }
            self.settingsTask = nil
            self.settingsLoading = false
        }
    }

    private func cancelSettingsLoad() {
        cancelStorageLoad()
        settingsRequestID = nil
        settingsTask?.cancel()
        settingsTask = nil
        settingsLoading = false
    }

    private func loadStorage(client: DriveClient, expected: DeviceIdentity, automatically: Bool) {
        guard storageTask == nil, expected.household?.administrator != false else { return }
        storageTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.storageTask = nil } }
            do {
                let value = try await client.storage()
                guard !Task.isCancelled, self.sameDevice(as: expected) else { return }
                self.saveStorage(value)
            } catch {
                guard !Task.isCancelled, self.sameDevice(as: expected) else { return }
                self.reportRefresh(error, automatically: automatically)
            }
        }
    }

    /// The share screen refreshes the node's HTTPS status before it says
    /// whether a network-drive folder stops at a 4 GB ZIP.
    func refreshStorage() {
        guard let client, let expected = identity else { return }
        loadStorage(client: client, expected: expected, automatically: true)
    }

    private func cancelStorageLoad() {
        storageTask?.cancel()
        storageTask = nil
    }

    private func saveStorage(_ value: StorageSettings) {
        storage = value.preservingUsage(from: storage)
        saveNodeInfo()
    }

    private func loadSettingsPart(_ part: SettingsPart, client: DriveClient,
                                  expected: DeviceIdentity, request: UUID, revision: Int, automatically: Bool) async {
        func stillCurrent() -> Bool {
            !Task.isCancelled && settingsRequestID == request && sameDevice(as: expected)
        }
        do {
            switch part {
            case .version:
                let value = try await client.health().version
                guard stillCurrent() else { return }
                serverVersion = value
            case .profile:
                await refreshProfile()
            case .deviceName:
                guard let credential = expected.household else { return }
                let binding = try await client.householdCall("identity.get")
                guard stillCurrent(), deviceNameRevision == revision,
                      !renamingDevices.contains(credential.deviceID),
                      binding["device_id"]?.stringValue == credential.deviceID,
                      let name = binding["label"]?.stringValue else { return }
                try synchronizeDeviceName(name, expected: expected)
            }
            saveNodeInfo()
        } catch {
            guard stillCurrent() else { return }
            reportRefresh(error, automatically: automatically)
        }
    }

    /// Returns an error for the editor to show without dismissing the draft.
    func setStorageLimit(gb: Int) async -> String? {
        guard let client, let expected = identity else { return L("Connect to a node before changing its storage limit.") }
        do {
            let saved = try await client.setStorageLimit(gb: gb)
            guard sameDevice(as: expected) else { return nil }
            cancelStorageLoad()
            saveStorage(saved)
            showToast(saved.restartRequired
                      ? L("Storage limit saved. Restart Leither for it to take effect.")
                      : L("Storage limit saved."), duration: .seconds(6))
            return nil
        } catch {
            return phrase(error)
        }
    }

    func refreshProfile(force: Bool = false) async {
        guard let client, let expected = identity else { return }
        let key = "lifedrive.profile.last-check." + expected.cacheIdentity
        let now = Date().timeIntervalSince1970
        let last = UserDefaults.standard.double(forKey: key)
        guard force || now < last || now - last >= 300 else { return }
        let revision = profileRevision
        do {
            let latest = try await client.profile()
            guard !Task.isCancelled, sameDevice(as: expected), revision == profileRevision else { return }
            profile = latest
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
            saveNodeInfo()
        } catch { /* Keep the saved profile when the node is unavailable. */ }
    }

    func setAvatar(_ data: Data) async -> String? {
        guard let client, let expected = identity else { return L("Connect to a node before changing your username.") }
        profileRevision += 1
        do {
            // Read the latest text fields so replacing the picture preserves the profile.
            let current = try await client.profile()
            guard sameDevice(as: expected) else { return L("Cancelled") }
            let saved = try await client.setAvatar(data, displayName: current.displayName, bio: current.bio)
            guard sameDevice(as: expected) else { return L("Cancelled") }
            profileRevision += 1
            profile = saved
            saveNodeInfo()
            return nil
        } catch { return phrase(error) }
    }

    /// Returns an error for the editor to show without dismissing the draft.
    func setProfile(displayName: String, bio: String) async -> String? {
        guard let client, let expected = identity else { return L("Connect to a node before changing your username.") }
        do {
            let saved = try await client.setProfile(displayName: displayName, bio: bio)
            guard sameDevice(as: expected) else { return nil }
            profileRevision += 1
            profile = saved
            saveNodeInfo()
            showToast(L("Username saved."))
            return nil
        } catch {
            return phrase(error)
        }
    }

    // MARK: - Plumbing

    func setDeviceName(_ name: String) async -> String? {
        guard let identity else { return L("Connect to a node before changing the device name.") }
        return await renameDevice(identity.household?.deviceID ?? "local", to: name)
    }

    private func sameDevice(as expected: DeviceIdentity?) -> Bool {
        guard let expected, let identity else { return false }
        return identity.uid == expected.uid && identity.cacheIdentity == expected.cacheIdentity &&
            identity.household?.deviceID == expected.household?.deviceID
    }

    private func updateDeviceRow(_ deviceID: String, name: String) {
        if let index = devices.firstIndex(where: { $0["id"]?.stringValue == deviceID }) {
            devices[index]["label"] = .string(name)
        }
    }

    private func synchronizeDeviceName(_ name: String, expected: DeviceIdentity) throws {
        guard sameDevice(as: expected) else { return }
        if identity?.label != name || DeviceIdentityStore.current()?.label != name {
            identity = try DeviceIdentityStore.updateLabel(name, matching: expected)
            deviceNameRevision += 1
        }
        if let deviceID = expected.household?.deviceID { updateDeviceRow(deviceID, name: name) }
    }

    /// Both Settings and My devices use this optimistic rename path.
    private func renameDevice(_ deviceID: String, to value: String) async -> String? {
        guard let expected = identity else { return L("This phone is not paired.") }
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 240, !name.contains(where: { "\0\r\n".contains($0) }) else {
            return L("Enter a shorter device name on one line.")
        }
        guard !renamingDevices.contains(deviceID) else { return L("This device name is already being saved.") }
        let isSelf = expected.household?.deviceID == deviceID || expected.household == nil
        let previous = isSelf ? expected.label : devices.first { $0["id"]?.stringValue == deviceID }?["label"]?.stringValue
        renamingDevices.insert(deviceID)
        deviceNameRevision += 1
        if isSelf { identity = expected.named(name) }
        updateDeviceRow(deviceID, name: name)
        var committed = false
        defer {
            if sameDevice(as: expected) {
                renamingDevices.remove(deviceID)
                deviceNameRevision += 1
                if expected.household != nil { loadDevices() }
            }
        }
        do {
            if expected.household != nil {
                guard let client else { throw DeviceIdentityError.notPaired }
                _ = try await client.householdCall("devices.rename", ["device_id": deviceID, "label": name])
                committed = true
            }
            guard sameDevice(as: expected) else { return nil }
            if isSelf { try synchronizeDeviceName(name, expected: expected) }
            return nil
        } catch {
            guard sameDevice(as: expected) else { return nil }
            if committed {
                return L("The name was saved on the node, but could not be saved on this phone. Reopen Settings to sync it.")
            }
            if isSelf { identity = expected }
            if let previous { updateDeviceRow(deviceID, name: previous) }
            return phrase(error)
        }
    }

    private func validFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
        ![".lifedrive-trash", ".lifedrive-pending"].contains(name) &&
        !name.contains("/") && !name.contains("\\") && !name.contains("\0")
    }

    private func selectedRoots(_ selection: [DriveObject]) -> [DriveObject] {
        var seen: Set<String> = []
        return selection.filter { object in
            seen.insert(object.path).inserted && !selection.contains { object.path.hasPrefix($0.path + "/") }
        }
    }

    private func applyingFileChanges(to listing: [DriveObject], backups: Bool = false) -> [DriveObject] {
        let changes = fileChanges.values.filter { $0.backups == backups }
        var result = listing
        for change in changes {
            for added in change.added where !result.contains(where: { $0.path == added.path }) {
                result.append(added)
            }
        }
        let removed = changes.reduce(into: Set<String>()) { $0.formUnion($1.removedRoots) }
        result.removeAll { object in
            removed.contains(object.path) || removed.contains { object.path.hasPrefix($0 + "/") }
        }
        return result
    }

    private func beginFileChange(_ change: FileChange) -> UUID {
        let token = UUID()
        fileChanges[token] = change
        listingRevision += 1
        applyPendingChanges(backups: change.backups)
        return token
    }

    private func beginTrash(_ object: DriveObject) -> UUID {
        let listed = object.isBackup ? backupObjects : objects
        let removed = listed.filter { $0.path == object.path || $0.path.hasPrefix(object.path + "/") }
        let deleted = object.isBackup ? backupTrash : trashed
        let pending = DriveObject(trashing: object)
        return beginFileChange(FileChange(backups: object.isBackup, removed: removed, removedRoots: [object.path],
                                          trashAdded: deleted.contains(where: { $0.id == pending.id }) ? [] : [pending]))
    }

    private func finishFileChange(_ token: UUID, succeeded: Bool) {
        guard let change = fileChanges.removeValue(forKey: token) else { return }
        listingRevision += 1
        if succeeded { noteChanged(change.added) }
        var listed = change.backups ? backupObjects : objects
        var deleted = change.backups ? backupTrash : trashed
        if !succeeded {
            let added = Set(change.added.map(\.path))
            listed.removeAll { added.contains($0.path) }
            // Restore only this request's rows, preserving other changes made
            // while the node was answering.
            for removed in change.removed where !listed.contains(where: { $0.path == removed.path }) {
                listed.append(removed)
            }
            let trashAdded = Set(change.trashAdded.map(\.id))
            deleted.removeAll { trashAdded.contains($0.id) }
            for removed in change.trashRemoved where !deleted.contains(where: { $0.id == removed.id }) { deleted.append(removed) }
        }
        if change.backups { backupObjects = listed; backupTrash = deleted }
        else { objects = listed; trashed = deleted }
        applyPendingChanges(backups: change.backups)
        if change.backups { saveBackupListing() }
    }

    private func applyingTrashChanges(to listing: [DriveObject], backups: Bool) -> [DriveObject] {
        let changes = fileChanges.values.filter { $0.backups == backups }
        let removed = Set(changes.flatMap { $0.trashRemoved.map(\.id) })
        var result = listing.filter { !removed.contains($0.id) }
        for added in changes.flatMap(\.trashAdded) where !result.contains(where: { $0.id == added.id }) {
            result.append(added)
        }
        return result
    }

    private func applyPendingChanges(backups: Bool) {
        if backups {
            backupObjects = applyingFileChanges(to: backupObjects, backups: true)
            backupTrash = applyingTrashChanges(to: backupTrash, backups: true)
        } else {
            objects = applyingFileChanges(to: objects)
            trashed = applyingTrashChanges(to: trashed, backups: false)
        }
    }

    /// Runs a change and re-lists after it.
    ///
    /// `revert` undoes a screen that was updated before the node was asked. It
    /// runs only on the failing path, because the refresh is what corrects the
    /// listing when the call succeeds -- including a cancelled call, which
    /// report stays quiet about but which did not delete anything either.
    private func mutate(backups: Bool = false, revert: (() -> Void)? = nil,
                        _ body: @Sendable (DriveClient) async throws -> Void) async {
        guard let client = backups ? backupClient : client else { return }
        await autoSync.beginUserWrite()
        defer { autoSync.endUserWrite() }
        busy = true
        defer { busy = false }
        do {
            listingRevision += 1
            try await body(client)
            listingRevision += 1
            await refresh()
        } catch {
            revert?()
            report(error)
        }
    }

    private func report(_ error: Error) {
        // A cancelled call is a screen that closed, not a fault to announce.
        if Self.wasCancelled(error) || offlineExplains(error) { return }
        message = phrase(error)
    }

    /// A lost connection, already retried where that is safe, with a node that then
    /// failed its check too. The Offline row says so and clears itself on recovery,
    /// and a change has already rolled its rows back, so an alert would add nothing.
    /// One the node answered that check after is unexpected, and is still reported.
    private func offlineExplains(_ error: Error) -> Bool {
        Self.isConnectionFailure(error) && NodeConnection.shared.offline
    }

    /// Whether a call ended because whoever asked for it went away. SwiftUI
    /// cancels a screen's `.task` when the screen goes, so this is the ordinary
    /// consequence of leaving a tab -- and it arrives as `CancellationError`
    /// through the RPC and as `URLError.cancelled` from a plain download.
    private static func wasCancelled(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Turns a node's code into something a person can act on. Codes that are
    /// not recognised are shown as themselves rather than replaced by a generic
    /// sentence, because an unrecognised code is a bug report.
    private func phrase(_ error: Error) -> String {
        // Leither answers a passport it will not accept with "checkSign false",
        // which says nothing to the person holding the phone. It means the node
        // would not verify this identity's signature -- in practice an identity
        // that belongs to a different node, or one the node no longer knows.
        if case HproseError.remote(let message) = error, message.contains("checkSign") {
            return L("Your node would not accept this identity. Check it was created on the node this phone is pointed at.")
        }
        guard let failure = error as? LifeDriveError else { return error.localizedDescription }
        // The code becomes a sentence; the detail, when there is one, says what
        // the network actually did, which is the part worth reporting back.
        let detail = failure.detail.map { " (\($0))" } ?? ""
        switch failure.code {
        case "lifedrive.device.offline":
            return L("You are offline. LifeDrive is showing what it last saw; pull to refresh once you are connected.")
        case "lifedrive.node.unresolved":
            return L("LifeDrive could not find your node's address.")
        case "lifedrive.node.unreachable":
            return L("Your node stopped answering. Pull to try again.{0}", detail)
        case "lifedrive.node.outdated":
            return L("Your node is running an older LifeDrive that does not know how to sign a browser in. Update the node, then try again.")
        case "lifedrive.node.unreadable":
            return L("Your node sent a reply LifeDrive could not read.")
        case "lifedrive.auth.not_owner", "lifedrive.security.permission_denied":
            return L("This identity is not authorized for that LifeDrive.")
        case "lifedrive.auth.identity_mismatch":
            return L("The node signed in a different identity than this phone holds.")
        case "lifedrive.qr_login.invalid_payload":
            return L("That sign-in code could not be sealed for the browser.")
        case "lifedrive.pending.destination_unknown":
            return L("That upload link is gone. Choose a folder for this file.")
        case "lifedrive.share.password_required":
            return L("An upload link needs a password.")
        default:
            return failure.code
        }
    }
}
