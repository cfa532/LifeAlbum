import SwiftUI
import QuickLook
import UserNotifications
import Photos
import UniformTypeIdentifiers

struct NetworkDownloadJob: Codable, Identifiable {
    let id: UUID
    let scope: String
    let generation: UInt64
    let drive: NetworkDrive?
    let entry: NetworkEntry
    var object: DriveObject? = nil
    var acknowledged: Bool? = nil
    var deviceFileName: String? = nil
    var photosSaved: Bool? = nil
    var offset: Int64 = 0
    var state = "queued"
    var failure: String?

    var photoResourceType: PHAssetResourceType? {
        let kind = object?.previewKind ?? driveKind(for: entry.name)
        if kind == "image" { return .photo }
        if kind == "video" { return .video }
        if let type = UTType(filenameExtension: (entry.name as NSString).pathExtension) {
            if type.conforms(to: .image) { return .photo }
            if type.conforms(to: .movie) { return .video }
        }
        return nil
    }
}

/// Screen-independent, checkpointed reads using a separate system-owned session.
@MainActor
final class NetworkDownloadManager: ObservableObject {
    static let shared = NetworkDownloadManager()
    @Published private(set) var jobs: [NetworkDownloadJob] = []
    @Published private(set) var savingToPhotos: Set<UUID> = []
    private var photosAuthorization: Task<PHAuthorizationStatus, Never>?
    private var allJobs: [NetworkDownloadJob] = []
    private var worker: Task<Void, Never>?
    private var activeID: UUID?
    private var workerToken = UUID()
    private var transportStop: Task<Void, Never>?
    private var scope: String?
    private weak var model: AppModel?
    private var backgroundJobIDs: Set<UUID> = []
    private lazy var background: ContinuedTransferExecution = {
        let execution = ContinuedTransferExecution(.downloads)
        execution.didStart = { [weak self] in
            guard let self, let model = self.model else { return }
            self.resume(model: model)
        }
        execution.didExpire = { [weak self] in self?.interruptBackgroundDownloads() }
        return execution
    }()
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NetworkDownloads", isDirectory: true)

    private init() {
        if let data = try? Data(contentsOf: directory.appendingPathComponent("jobs.json")),
           let saved = try? JSONDecoder().decode([NetworkDownloadJob].self, from: data) {
            allJobs = saved
        }
    }
    func file(_ job: NetworkDownloadJob) -> URL {
        directory.appendingPathComponent(job.id.uuidString, isDirectory: true).appendingPathComponent(job.entry.name)
    }
    private func persist() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(allJobs).write(to: directory.appendingPathComponent("jobs.json"), options: .atomic)
        publish()
        updateBackgroundProgress()
    }
    private func publish() { jobs = allJobs.filter { $0.scope == scope } }

    func resume(model: AppModel, requestBackground: Bool = false) {
        self.model = model
        let account = model.identity?.cacheIdentity
        if scope != account {
            worker?.cancel(); worker = nil; activeID = nil; workerToken = UUID()
            finishBackground()
            if let old = scope { Task { await BackupUploadTransport.networkDownloads.cancel(scope: old) } }
            scope = account
        }
        publish()
        guard let account, model.client != nil else { return }
        let pending = allJobs.filter { $0.scope == account && ["queued", "downloading"].contains($0.state) && !savingToPhotos.contains($0.id) }
        if requestBackground, !pending.isEmpty {
            if pending.contains(where: { $0.photoResourceType != nil }),
               PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined, photosAuthorization == nil {
                // Request access from the user's Download/Resume action, even
                // when this media file is waiting behind another download.
                photosAuthorization = Task { await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
            }
            if !background.isRequested { backgroundJobIDs = [] }
            backgroundJobIDs.formUnion(pending.map(\.id))
            _ = background.request()
            updateBackgroundProgress()
        }
        guard worker == nil else { return }
        guard !pending.isEmpty else { finishBackground(); return }
        let token = UUID()
        workerToken = token
        worker = Task {
            await run(model: model, account: account)
            if workerToken == token { worker = nil; activeID = nil; finishBackground() }
        }
    }
    func add(_ entry: NetworkEntry, drive: NetworkDrive, model: AppModel) {
        guard !entry.folder, !entry.name.isEmpty, entry.name != ".", entry.name != "..",
              !entry.name.contains("/"), !entry.name.contains("\\"), let scope = model.identity?.cacheIdentity else { return }
        if let existing = allJobs.first(where: { $0.scope == scope && $0.drive?.id == drive.id && $0.entry.path == entry.path &&
            $0.entry.version == entry.version && $0.state != "complete" }) {
            if ["paused", "failed"].contains(existing.state) { retry(existing) }
            resume(model: model, requestBackground: true)
            return
        }
        let job = NetworkDownloadJob(id: UUID(), scope: scope, generation: model.contentGeneration, drive: drive, entry: entry)
        allJobs.append(job)
        do { try persist(); resume(model: model, requestBackground: true) }
        catch {
            allJobs.removeAll { $0.id == job.id }
            model.message = error.localizedDescription
        }
    }
    func add(_ object: DriveObject, model: AppModel) {
        guard !object.isFolder, let scope = model.identity?.cacheIdentity else { return }
        let entry = NetworkEntry(.map(["name": .string(object.displayName), "path": .string(object.readPath),
            "folder": .bool(false), "size": .int(object.size), "version": .string(object.contentID)]))
        guard !entry.name.isEmpty, entry.name != ".", entry.name != "..", !entry.name.contains("/"), !entry.name.contains("\\") else { return }
        if let existing = allJobs.first(where: { $0.scope == scope && $0.object?.id == object.id && $0.object?.contentID == object.contentID &&
            $0.state != "complete" }) {
            if ["paused", "failed"].contains(existing.state) { retry(existing) }
            resume(model: model, requestBackground: true)
            return
        }
        var job = NetworkDownloadJob(id: UUID(), scope: scope, generation: model.contentGeneration, drive: nil, entry: entry)
        job.object = object
        allJobs.append(job)
        do { try persist(); resume(model: model, requestBackground: true) }
        catch { allJobs.removeAll { $0.id == job.id }; model.message = error.localizedDescription }
    }
    func acknowledge(_ job: NetworkDownloadJob) {
        do { try update(job.id) { $0.acknowledged = true } }
        catch { model?.message = error.localizedDescription }
    }
    func retry(_ job: NetworkDownloadJob) {
        guard !savingToPhotos.contains(job.id) else { return }
        do {
            try update(job.id) { $0.state = "queued"; $0.failure = nil; $0.acknowledged = nil }
            if let model { resume(model: model, requestBackground: true) }
        } catch { model?.message = error.localizedDescription }
    }
    func pause(_ job: NetworkDownloadJob) {
        guard !savingToPhotos.contains(job.id) else { return }
        do { try update(job.id) { $0.state = "paused" } }
        catch { model?.message = error.localizedDescription; return }
        if activeID == job.id {
            worker?.cancel(); worker = nil; activeID = nil; workerToken = UUID()
            let stop = Task { await BackupUploadTransport.networkDownloads.cancel(scope: job.scope, source: "network-download") }
            transportStop = stop
            Task {
                await stop.value
                if let model { resume(model: model) }
            }
        }
        finishBackgroundIfIdle()
    }

    func dismiss(_ job: NetworkDownloadJob) {
        // Failure records remain until this explicit action; successful downloads
        // remain available until removed from Downloads by the recipient.
        guard job.id != activeID || job.state == "failed" || job.state == "complete" else { return }
        allJobs.removeAll { $0.id == job.id }
        do { try persist(); try? FileManager.default.removeItem(at: file(job).deletingLastPathComponent()) }
        catch { model?.message = error.localizedDescription }
    }
    func cancel(_ job: NetworkDownloadJob) {
        guard !savingToPhotos.contains(job.id) else { return }
        let active = activeID == job.id
        if active {
            worker?.cancel(); worker = nil; activeID = nil; workerToken = UUID()
        }
        allJobs.removeAll { $0.id == job.id }
        do { try persist(); try? FileManager.default.removeItem(at: file(job).deletingLastPathComponent()) }
        catch { model?.message = error.localizedDescription }
        if active {
            let stop = Task { await BackupUploadTransport.networkDownloads.cancel(scope: job.scope, source: "network-download") }
            transportStop = stop
            Task {
                await stop.value
                if let model { resume(model: model) }
            }
        }
        finishBackgroundIfIdle()
    }

    private func updateBackgroundProgress() {
        guard background.isRequested else { return }
        let tracked = allJobs.filter { $0.scope == scope && backgroundJobIDs.contains($0.id) }
        let total = tracked.reduce(0.0) { $0 + Double(max(0, $1.entry.size)) }
        let saved = tracked.reduce(0.0) { $0 + Double(max(0, min($1.offset, $1.entry.size))) }
        let current = tracked.first { $0.id == activeID } ?? tracked.first { ["queued", "downloading"].contains($0.state) }
        let message: String
        if let current {
            let percent = Int(Double(current.offset) / Double(max(1, current.entry.size)) * 100)
            message = L("Downloading {0} · {1}%", current.entry.name, percent)
        } else { message = L("Preparing download…") }
        background.update(fraction: total > 0 ? saved / total : 0, message: message)
    }

    private func finishBackgroundIfIdle() {
        if !allJobs.contains(where: { $0.scope == scope && ["queued", "downloading"].contains($0.state) }) {
            finishBackground()
        }
    }

    private func finishBackground() {
        let completed = !backgroundJobIDs.isEmpty && backgroundJobIDs.allSatisfy { id in
            allJobs.contains { $0.id == id && $0.state == "complete" }
        }
        background.finish(success: completed)
        backgroundJobIDs = []
    }

    private func interruptBackgroundDownloads() {
        guard let scope else { return }
        let pending = allJobs.indices.filter { allJobs[$0].scope == scope && ["queued", "downloading"].contains(allJobs[$0].state) }
        let interruptedID = activeID ?? pending.first.map { allJobs[$0].id }
        worker?.cancel(); worker = nil; activeID = nil; workerToken = UUID()
        for index in pending {
            // PhotoKit owns an already submitted save. Keep its source file
            // until its completion reports whether the original was imported.
            if savingToPhotos.contains(allJobs[index].id) { continue }
            if allJobs[index].id == interruptedID {
                allJobs[index].state = "failed"
                allJobs[index].failure = L("Downloading was interrupted. Resume it from Share & receive.")
                allJobs[index].acknowledged = nil
            } else { allJobs[index].state = "paused" }
        }
        do { try persist() } catch { model?.message = error.localizedDescription }
        backgroundJobIDs = []
        // Stop submitted reads too, and wait for them before any explicit Resume.
        transportStop = Task { await BackupUploadTransport.networkDownloads.cancel(scope: scope, source: "network-download") }
    }

    private func update(_ id: UUID, _ body: (inout NetworkDownloadJob) -> Void) throws {
        guard let index = allJobs.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        body(&allJobs[index]); try persist()
    }

    private var deviceDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    private func deviceFile(_ job: NetworkDownloadJob) -> URL? {
        guard let name = job.deviceFileName, !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\") else { return nil }
        return deviceDirectory.appendingPathComponent(name)
    }

    private func publishToDevice(_ job: NetworkDownloadJob) throws {
        let files = FileManager.default
        try files.createDirectory(at: deviceDirectory, withIntermediateDirectories: true)
        let original = deviceDirectory.appendingPathComponent(job.entry.name)
        var destination = original
        var suffix = 1
        while files.fileExists(atPath: destination.path) {
            let ext = original.pathExtension
            let stem = original.deletingPathExtension().lastPathComponent
            let name = "\(stem) (\(suffix))" + (ext.isEmpty ? "" : ".\(ext)")
            destination = deviceDirectory.appendingPathComponent(name)
            suffix += 1
        }
        // Checkpoint the final name before the atomic move. After interruption,
        // a moved original can be recognized without downloading it again.
        try update(job.id) { $0.deviceFileName = destination.lastPathComponent }
        try files.moveItem(at: file(job), to: destination)
    }

    private func completionText(_ job: NetworkDownloadJob) -> String {
        let saved = allJobs.first { $0.id == job.id } ?? job
        if saved.photosSaved == true { return L("Saved {0} to Photos on this iPhone.", job.entry.name) }
        return L("Saved {0} to Files on this iPhone.", saved.deviceFileName ?? job.entry.name)
    }

    private func requirePhotosAccess() async throws {
        var permission = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if permission == .notDetermined, let photosAuthorization { permission = await photosAuthorization.value }
        guard permission == .authorized || permission == .limited else {
            throw HouseholdError(L("Allow LifeDrive to add photos in iPhone Settings, then try again."))
        }
    }

    private func publishToPhotos(_ job: NetworkDownloadJob, type: PHAssetResourceType) async throws {
        savingToPhotos.insert(job.id)
        defer { savingToPhotos.remove(job.id) }
        let name = job.entry.name, url = file(job)
        background.update(fraction: 0, message: L("Saving to Photos…"))
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = name
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: type, fileURL: url, options: options)
            }
        } catch {
            let failure = L("Photos could not save this file. It may use an unsupported format. {0}", error.localizedDescription)
            try? update(job.id) { $0.state = "failed"; $0.failure = failure; $0.acknowledged = nil }
            throw HouseholdError(failure)
        }
        // Record PhotoKit's confirmed save even if iOS stopped the download
        // worker while the import was finishing, so Resume cannot import twice.
        try update(job.id) { $0.photosSaved = true; $0.state = "complete"; $0.failure = nil }
        try? FileManager.default.removeItem(at: file(job).deletingLastPathComponent())
    }

    private func run(model: AppModel, account: String) async {
        await transportStop?.value
        guard !Task.isCancelled else { return }
        await BackupUploadTransport.networkDownloads.reconcile(activeScope: account, enabledSources: ["network-download"])
        do { try await BackupUploadTransport.networkDownloads.drain(scope: account) }
        catch { return }
        while !Task.isCancelled, scope == account, let client = model.client,
              let job = allJobs.first(where: { $0.scope == account && ["queued", "downloading"].contains($0.state) && !savingToPhotos.contains($0.id) }) {
            activeID = job.id
            func current() throws {
                try Task.checkCancellation()
                guard model.identity?.cacheIdentity == job.scope, model.contentGeneration == job.generation else {
                    throw HouseholdError(L("The drive changed. Refresh it before retrying; local files are preserved."))
                }
            }
            do {
                try current()
                if job.photosSaved == true {
                    try update(job.id) { $0.state = "complete" }
                    await finished(job, model: model)
                    guard !Task.isCancelled, scope == account else { return }
                    activeID = nil
                    continue
                }
                let downloadClient: DriveClient
                if let object = job.object {
                    guard let scoped = model.client(for: object) else { throw HouseholdError(L("Connect to your node first.")) }
                    downloadClient = scoped
                } else { downloadClient = client }
                guard job.offset >= 0, job.offset <= job.entry.size else { throw HouseholdError(L("The file changed. Refresh the folder and download again.")) }
                let url = file(job)
                if job.offset == job.entry.size,
                   !FileManager.default.fileExists(atPath: url.path), let saved = deviceFile(job),
                   let size = try? saved.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   Int64(size) == job.entry.size {
                    try update(job.id) { $0.state = "complete" }
                    await finished(job, model: model)
                    guard !Task.isCancelled, scope == account else { return }
                    activeID = nil
                    continue
                }
                if job.photoResourceType != nil {
                    try await requirePhotosAccess()
                    try current()
                }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: url.path) {
                    guard job.offset == 0 else { throw HouseholdError(L("Cannot create download file.")) }
                    guard FileManager.default.createFile(atPath: url.path, contents: nil,
                        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
                        throw HouseholdError(L("Cannot create download file."))
                    }
                }
                let output = try FileHandle(forWritingTo: url)
                defer { try? output.close() }
                guard try output.seekToEnd() >= UInt64(job.offset) else { throw HouseholdError(L("Cannot create download file.")) }
                try output.truncate(atOffset: UInt64(job.offset))
                try output.seek(toOffset: UInt64(job.offset))
                var offset = job.offset
                try update(job.id) { $0.state = "downloading" }
                let policy = BackupTransferPolicy(scope: account, source: "network-download", wifiOnly: false)
                while offset < job.entry.size {
                    try current()
                    // Bounded encrypted RPC replies fit the transport's metadata
                    // buffer. A checkpoint follows each verified, durable write.
                    let count = min(Int64(min(NetworkReadLimit.value, 1024 * 1024)), job.entry.size - offset)
                    let data = try await BackupTransferContext.$policy.withValue(policy) {
                        if let drive = job.drive {
                            let reply = try await client.householdCall("network.read", ["id": drive.id, "path": job.entry.path,
                                "version": job.entry.version, "offset": String(offset), "count": String(count)])
                            guard reply["size"]?.intValue == job.entry.size,
                                  let encoded = reply["data"]?.stringValue, let data = Data(base64Encoded: encoded) else {
                                throw HouseholdError(L("The file changed. Refresh the folder and download again."))
                            }
                            return data
                        }
                        guard let object = job.object else { throw HouseholdError(L("The request could not be completed.")) }
                        return try await downloadClient.downloadRange(object, offset: offset, count: count)
                    }
                    try current()
                    guard !data.isEmpty, data.count <= count else {
                        throw HouseholdError(L("The file changed. Refresh the folder and download again."))
                    }
                    try output.write(contentsOf: data); try output.synchronize()
                    offset += Int64(data.count)
                    try update(job.id) { $0.offset = offset }
                }
                try current()
                try output.synchronize()
                try output.close()
                if let type = job.photoResourceType { try await publishToPhotos(job, type: type) }
                else {
                    try publishToDevice(job)
                    try update(job.id) { $0.state = "complete" }
                }
                if scope == account {
                    await finished(job, model: model)
                }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, scope == account else { return }
                do { try update(job.id) { $0.state = "failed"; $0.failure = error.localizedDescription; $0.acknowledged = nil } }
                catch { model.message = error.localizedDescription; return }
                // Keep the durable prefix for an explicit Resume.
                await notify(job, text: error.localizedDescription)
            }
            guard !Task.isCancelled, scope == account else { return }
            activeID = nil
        }
    }
    /// One notice per finished download. While iOS shows the downloads'
    /// progress item, that item reports it; otherwise the app does while on
    /// screen, and a notification does when it is not. A failure always
    /// gets a notification.
    private func finished(_ job: NetworkDownloadJob, model: AppModel) async {
        if background.isGranted { return }
        if model.isForeground { model.showToast(completionText(job)) }
        else { await notify(job, text: completionText(job)) }
    }

    private func notify(_ job: NetworkDownloadJob, text: String) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = job.entry.name; content.body = text
        try? await center.add(UNNotificationRequest(identifier: "network-download-" + job.id.uuidString, content: content, trigger: nil))
    }
}

/// Keeps background transfers and error reporting alive without a floating banner.
struct NetworkDownloadStatusView: View {
    @ObservedObject private var downloads = NetworkDownloadManager.shared
    @EnvironmentObject private var model: AppModel
    private var failed: NetworkDownloadJob? { downloads.jobs.first { $0.state == "failed" && $0.acknowledged != true } }
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
        .onChange(of: model.identity, initial: true) { _, _ in downloads.resume(model: model) }
        .onChange(of: model.contentGeneration) { _, _ in downloads.resume(model: model) }
        .onChange(of: model.stage) { _, _ in downloads.resume(model: model) }
        .alert(L("Download"), isPresented: Binding(get: {
            failed != nil && !model.pairing && !model.mediaViewerPresented
        }, set: { _ in })) {
            Button(L("OK")) { if let failed { downloads.acknowledge(failed) } }
        } message: {
            if let failed { Text(failed.entry.name + "\n" + (failed.failure ?? L("The request could not be completed."))) }
        }
    }
}

struct NetworkDownloadsSection: View {
    @ObservedObject private var downloads = NetworkDownloadManager.shared
    private var ongoing: [NetworkDownloadJob] {
        downloads.jobs.filter { ["queued", "downloading", "paused", "failed"].contains($0.state) }
    }
    var body: some View {
        if !ongoing.isEmpty {
            Section(L("Downloads")) {
                ForEach(ongoing) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(job.entry.name).lineLimit(2)
                        Text(job.photoResourceType != nil ? L("Photos") : L("Files"))
                            .font(.caption).foregroundStyle(.secondary)
                        let saving = downloads.savingToPhotos.contains(job.id)
                        let state = saving ? "Saving to Photos…" : job.state == "paused" ? "Paused" : job.state == "failed" ? "Stopped" : "Downloading…"
                        let percent = Int(Double(job.offset) / Double(max(1, job.entry.size)) * 100)
                        Text(L(state) + " · \(percent)% · " + ByteCountFormatter.string(fromByteCount: job.offset, countStyle: .file) + " / " + ByteCountFormatter.string(fromByteCount: job.entry.size, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                        ProgressView(value: Double(job.offset), total: Double(max(1, job.entry.size)))
                        HStack {
                            if ["paused", "failed"].contains(job.state) {
                                Button(L("Resume")) { downloads.retry(job) }
                            } else {
                                Button(L("Pause")) { downloads.pause(job) }
                            }
                            Button(L("Cancel")) { downloads.cancel(job) }
                        }.buttonStyle(.borderless).disabled(saving)
                        if let failure = job.failure { Text(failure).font(.footnote).foregroundStyle(.red) }
                    }
                }
            }
        }
    }
}
