import SwiftUI
import QuickLook
import UserNotifications

struct NetworkDownloadJob: Codable, Identifiable {
    let id: UUID
    let scope: String
    let generation: UInt64
    let drive: NetworkDrive?
    let entry: NetworkEntry
    var object: DriveObject? = nil
    var acknowledged: Bool? = nil
    var offset: Int64 = 0
    var state = "queued"
    var failure: String?
}

/// Screen-independent, checkpointed reads using a separate system-owned session.
@MainActor
final class NetworkDownloadManager: ObservableObject {
    static let shared = NetworkDownloadManager()
    @Published private(set) var jobs: [NetworkDownloadJob] = []
    private var allJobs: [NetworkDownloadJob] = []
    private var worker: Task<Void, Never>?
    private var activeID: UUID?
    private var workerToken = UUID()
    private var transportStop: Task<Void, Never>?
    private var scope: String?
    private weak var model: AppModel?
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
    }
    private func publish() { jobs = allJobs.filter { $0.scope == scope } }

    func resume(model: AppModel) {
        self.model = model
        let account = model.identity?.cacheIdentity
        if scope != account {
            worker?.cancel(); worker = nil; activeID = nil; workerToken = UUID()
            if let old = scope { Task { await BackupUploadTransport.networkDownloads.cancel(scope: old) } }
            scope = account
        }
        publish()
        guard worker == nil, let account, model.client != nil else { return }
        let token = UUID()
        workerToken = token
        worker = Task {
            await run(model: model, account: account)
            if workerToken == token { worker = nil; activeID = nil }
        }
    }
    func add(_ entry: NetworkEntry, drive: NetworkDrive, model: AppModel) {
        guard !entry.folder, !entry.name.isEmpty, entry.name != ".", entry.name != "..",
              !entry.name.contains("/"), !entry.name.contains("\\"), let scope = model.identity?.cacheIdentity else { return }
        if let existing = allJobs.first(where: { $0.scope == scope && $0.drive?.id == drive.id && $0.entry.path == entry.path &&
            $0.entry.version == entry.version && $0.state != "complete" }) {
            if ["paused", "failed"].contains(existing.state) { retry(existing) }
            return
        }
        let job = NetworkDownloadJob(id: UUID(), scope: scope, generation: model.contentGeneration, drive: drive, entry: entry)
        allJobs.append(job)
        do { try persist(); resume(model: model) }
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
            return
        }
        var job = NetworkDownloadJob(id: UUID(), scope: scope, generation: model.contentGeneration, drive: nil, entry: entry)
        job.object = object
        allJobs.append(job)
        do { try persist(); resume(model: model) }
        catch { allJobs.removeAll { $0.id == job.id }; model.message = error.localizedDescription }
    }
    func acknowledge(_ job: NetworkDownloadJob) {
        do { try update(job.id) { $0.acknowledged = true } }
        catch { model?.message = error.localizedDescription }
    }
    func retry(_ job: NetworkDownloadJob) {
        do {
            try update(job.id) { $0.state = "queued"; $0.failure = nil; $0.acknowledged = nil }
            if let model { resume(model: model) }
        } catch { model?.message = error.localizedDescription }
    }
    func pause(_ job: NetworkDownloadJob) {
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
    }

    private func update(_ id: UUID, _ body: (inout NetworkDownloadJob) -> Void) throws {
        guard let index = allJobs.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        body(&allJobs[index]); try persist()
    }
    private func run(model: AppModel, account: String) async {
        await transportStop?.value
        guard !Task.isCancelled else { return }
        await BackupUploadTransport.networkDownloads.reconcile(activeScope: account, enabledSources: ["network-download"])
        do { try await BackupUploadTransport.networkDownloads.drain(scope: account) }
        catch { return }
        while !Task.isCancelled, scope == account, let client = model.client,
              let job = allJobs.first(where: { $0.scope == account && ["queued", "downloading"].contains($0.state) }) {
            activeID = job.id
            func current() throws {
                try Task.checkCancellation()
                guard model.identity?.cacheIdentity == job.scope, model.contentGeneration == job.generation else {
                    throw HouseholdError(L("The drive changed. Refresh it before retrying; local files are preserved."))
                }
            }
            do {
                try current()
                let downloadClient: DriveClient
                if let object = job.object {
                    guard let scoped = model.client(for: object) else { throw HouseholdError(L("Connect to your node first.")) }
                    downloadClient = scoped
                } else { downloadClient = client }
                guard job.offset >= 0, job.offset <= job.entry.size else { throw HouseholdError(L("The file changed. Refresh the folder and download again.")) }
                let url = file(job)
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
                try update(job.id) { $0.state = "complete" }
                model.showToast(L("Saved {0}", job.entry.name))
                await notify(job, text: L("Saved {0}", job.entry.name))
            } catch is CancellationError { return }
            catch {
                do { try update(job.id) { $0.state = "failed"; $0.failure = error.localizedDescription; $0.acknowledged = nil } }
                catch { model.message = error.localizedDescription; return }
                // Keep the durable prefix for an explicit Resume.
                await notify(job, text: error.localizedDescription)
            }
            activeID = nil
        }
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
                        let state = job.state == "paused" ? "Paused" : job.state == "failed" ? "Stopped" : "Downloading…"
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
                        }.buttonStyle(.borderless)
                        if let failure = job.failure { Text(failure).font(.footnote).foregroundStyle(.red) }
                    }
                }
            }
        }
    }
}
