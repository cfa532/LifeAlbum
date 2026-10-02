import ExtensionFoundation
import Foundation
import Photos

// Retain the iOS 26 protocol so supported phones do not need iOS 27.
// No main-app process, background timer, or silent push is needed to receive
// PhotoKit's library-change launches. PhotoKit owns the actual byte transfer.
@main
struct LifeDrivePhotos: PHBackgroundResourceUploadExtension {
    private let runner = PhotoUploadRunner()
    func process() -> PHBackgroundResourceUploadProcessingResult { runner.process() }
    func notifyTermination() { runner.cancel() }
}

private final class PhotoUploadRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<PHBackgroundResourceUploadProcessingResult, Never>?

    func cancel() { lock.lock(); task?.cancel(); lock.unlock() }

    func process() -> PHBackgroundResourceUploadProcessingResult {
        let done = DispatchSemaphore(value: 0)
        let result = ResultBox()
        lock.lock()
        guard task == nil else { lock.unlock(); return .failure }
        let work = Task.detached {
            let value: PHBackgroundResourceUploadProcessingResult
            do { value = try await Self.run() } catch { value = .failure }
            result.set(value); done.signal()
            return value
        }
        task = work
        lock.unlock()
        // The old protocol is synchronous. All async work runs off the main
        // actor and every side effect checks cancellation and current consent.
        let finished = done.wait(timeout: .now() + 25) == .success
        if !finished { work.cancel() }
        // Keep the task registered until it actually exits, even on timeout.
        Task.detached { [self] in
            _ = await work.value
            clearTask()
        }
        return finished ? result.get() : .failure
    }

    private func clearTask() { lock.lock(); task = nil; lock.unlock() }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var result: PHBackgroundResourceUploadProcessingResult = .failure
        func set(_ value: PHBackgroundResourceUploadProcessingResult) { lock.lock(); result = value; lock.unlock() }
        func get() -> PHBackgroundResourceUploadProcessingResult { lock.lock(); defer { lock.unlock() }; return result }
    }

    private static func jobs(_ action: PHAssetResourceUploadJob.Action) -> [PHAssetResourceUploadJob] {
        let fetched = PHAssetResourceUploadJob.fetchJobs(action: action, options: nil)
        return (0..<fetched.count).map { fetched.object(at: $0) }
    }

    private static func change(_ job: PHAssetResourceUploadJob, cancel: Bool = false, retry: URLRequest? = nil) throws {
        try Task.checkCancellation()
        try PHPhotoLibrary.shared().performChangesAndWait {
            let change = PHAssetResourceUploadJobChangeRequest(for: job)
            if cancel { change?.cancel() }
            else if let retry { change?.retry(destination: retry) }
            else { change?.acknowledge() }
        }
    }

    private static func run() async throws -> PHBackgroundResourceUploadProcessingResult {
        let initial = try PhotoBackupStore.read()
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
              let configuration = initial.configuration else {
            // Disabled configurations have no authority to create more jobs.
            for job in jobs(.process) { try change(job, cancel: true) }
            for job in jobs(.acknowledge) { try change(job) }
            return .completed
        }
        let api = PhotoBackupAPI(configuration: configuration, access: try PhotoBackupStore.access())
        defer { api.close() }
        var progressed = false
        var active = Set<String>()
        for job in jobs(.process) {
            try PhotoBackupStore.require(configuration)
            let id = job.destination.value(forHTTPHeaderField: "X-LifeDrive-Resource") ?? ""
            let record = initial.resources[id]
            if job.destination.value(forHTTPHeaderField: "X-LifeDrive-Scope") != configuration.epoch ||
                record.map({ initial.receipts[$0.key]?.revision == $0.revision }) == true {
                try change(job, cancel: true); progressed = true
            } else { active.insert(id) }
        }
        let retryable = Set(jobs(.retry).map(\.localIdentifier))
        for job in jobs(.acknowledge) {
            try PhotoBackupStore.require(configuration)
            let id = job.destination.value(forHTTPHeaderField: "X-LifeDrive-Resource") ?? ""
            guard job.destination.value(forHTTPHeaderField: "X-LifeDrive-Scope") == configuration.epoch,
                  let resource = initial.resources[id] else { try change(job); progressed = true; continue }
            // The main app may already have confirmed this resource through
            // ordinary backup. That receipt is enough: asking the separate
            // Photos endpoint can fail and unnecessarily retry the same bytes.
            if initial.receipts[resource.key]?.revision == resource.revision {
                try change(job)
                try PhotoBackupStore.update { state in
                    if state.configuration == configuration { state.resources.removeValue(forKey: id) }
                }
                active.remove(id)
                progressed = true
                continue
            }
            // A lost response is not proof of a lost upload. Ask the node for
            // its durable receipt before sending the original a second time.
            if let receipt = try? await api.receipt(for: resource) {
                try PhotoBackupStore.update(notifyReceiptChanges: true) { state in
                    guard state.configuration == configuration else { throw CancellationError() }
                    state.record(receipt, for: resource.key)
                }
                try PhotoBackupStore.require(configuration)
                try change(job)
                try PhotoBackupStore.update { state in
                    if state.configuration == configuration { state.resources.removeValue(forKey: id) }
                }
                active.remove(id)
                progressed = true
            } else if job.state == .failed && retryable.contains(job.localIdentifier) {
                let destination = try await api.destination(for: resource)
                try PhotoBackupStore.require(configuration)
                try change(job, retry: destination)
                active.insert(id); progressed = true
            } else if job.state == .failed {
                try change(job)
                // Let PhotoKit back off before this resource is registered anew.
                return .failure
            } else { return .failure }
        }
        let known = try PhotoBackupStore.read().receipts
        let batch = try await PhotoChangeIndex.refresh(scope: configuration.scope, generation: configuration.generation)
        try PhotoBackupStore.require(configuration)
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(batch.pending.keys), options: options)
        var completed = batch.pending
        for index in 0..<assets.count { completed[assets.object(at: index).localIdentifier] = nil }
        defer { try? PhotoChangeIndex.acknowledge(completed, in: batch) }
        let capacity = max(0, PHAssetResourceUploadJob.jobLimit - active.count)
        let batchLimit = min(12, capacity)
        var created = 0
        for index in 0..<assets.count {
            try Task.checkCancellation()
            let asset = assets.object(at: index)
            guard asset.mediaType == .image || asset.mediaType == .video else {
                completed[asset.localIdentifier] = batch.pending[asset.localIdentifier]
                continue
            }
            var allResourcesSaved = true
            let revision = "\((asset.modificationDate ?? asset.creationDate ?? .distantPast).timeIntervalSince1970)"
            let resources = PHAssetResource.assetResources(for: asset).filter {
                [.photo, .video, .pairedVideo, .alternatePhoto].contains($0.type)
            }
            for (part, resource) in resources.enumerated() {
                let key = "photo:\(asset.localIdentifier):\(resource.type.rawValue):\(part)"
                if known[key]?.revision == revision { continue }
                allResourcesSaved = false
                let item = descriptor(resource, key: key, revision: revision, date: asset.creationDate ?? asset.modificationDate)
                if active.contains(item.id) { continue }
                guard created < batchLimit else { return progressed || !active.isEmpty ? .processing : .failure }
                let destination = try await api.destination(for: item)
                try PhotoBackupStore.update { state in
                    guard state.configuration == configuration else { throw CancellationError() }
                    state.resources[item.id] = item
                }
                try PhotoBackupStore.require(configuration)
                try PHPhotoLibrary.shared().performChangesAndWait {
                    _ = PHAssetResourceUploadJobChangeRequest.creationRequestForJob(destination: destination, resource: resource)
                }
                active.insert(item.id); created += 1; progressed = true
            }
            if allResourcesSaved { completed[asset.localIdentifier] = batch.pending[asset.localIdentifier] }
        }
        try PhotoBackupStore.update { state in
            guard state.configuration == configuration else { throw CancellationError() }
            state.lastCheck = Date()
        }
        // Request another invocation when PhotoKit completes outstanding jobs,
        // so their receipts are acknowledged even without another new photo.
        // Acknowledging the last receipt is finished work, not a reason to
        // request another run and enumerate the entire library again.
        return !active.isEmpty ? .processing : .completed
    }

    private static func descriptor(_ resource: PHAssetResource, key: String, revision: String, date: Date?) -> PhotoBackupResource {
        let leaf = (resource.originalFilename as NSString).lastPathComponent as NSString
        let ext = String(leaf.pathExtension.prefix(16)).filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        var stem = String(leaf.deletingPathExtension.prefix(48))
        for value in [":", "\\", "\n", "\r", "\0"] { stem = stem.replacingOccurrences(of: value, with: "_") }
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        while stem.utf8.count > 120 { stem.removeLast() }
        if stem.isEmpty || stem == "." || stem == ".." { stem = "File" }
        var month = ""
        if let date {
            let components = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
            if let year = components.year, let number = components.month { month = String(format: "/%04d/%02d", year, number) }
        }
        return PhotoBackupResource(key: key, revision: revision, stem: stem, fileExtension: ext, month: month)
    }
}
