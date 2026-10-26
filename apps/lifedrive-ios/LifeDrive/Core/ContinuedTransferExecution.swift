import BackgroundTasks
import Foundation

/// One user-started transfer session with durable checkpoints. iOS can expire
/// it or the user can cancel it; both stop the worker. A gracefully checkpointed
/// session is separate from whether every source item has been backed up.
@MainActor
final class ContinuedTransferExecution {
    /// `trash` is emptying a trash (or deleting a selection from it) for good;
    /// `changes` is any other change to many items, titled by what it does.
    enum Purpose: Equatable { case backup, files, copies, downloads, trash, changes(String) }
    private let purpose: Purpose
    private var title: String {
        switch purpose {
        case .backup: L("LifeDrive backup")
        case .files: L("LifeDrive uploads")
        case .copies: L("Copy to Files")
        case .downloads: L("Downloads")
        case .trash: L("Empty Trash")
        case .changes(let title): title
        }
    }
    private var preparing: String {
        switch purpose {
        case .backup: L("Preparing your backup…")
        case .files: L("Preparing uploads…")
        case .copies: L("Copy to Files")
        case .downloads: L("Preparing download…")
        case .trash: L("Deleting items from Trash…")
        case .changes(let title): title
        }
    }
    private var foregroundOnly: String {
        switch purpose {
        case .backup: L("Backup will continue while LifeDrive is open.")
        case .downloads: L("Keep LifeDrive open. Background downloading is unavailable right now.")
        case .files, .copies: L("Keep LifeDrive open. Background uploading is unavailable right now.")
        case .trash: L("Keep LifeDrive open. Background deleting is unavailable right now.")
        case .changes: L("Keep LifeDrive open. Background changes are unavailable right now.")
        }
    }
    private var waiting: String {
        switch purpose {
        case .backup: L("Waiting for iOS to allow background backup.")
        case .downloads: L("Waiting for iOS to allow background downloads.")
        case .files, .copies: L("Waiting for iOS to allow background uploads.")
        case .trash: L("Waiting for iOS to allow background deleting.")
        case .changes: L("Waiting for iOS to allow background changes.")
        }
    }
    private var identifierPrefix: String {
        switch purpose {
        case .backup: "backup."
        case .files: "uploads."
        case .copies: "copies."
        case .downloads: "downloads."
        case .trash: "trash."
        case .changes: "changes."
        }
    }
    /// Retained by a request's handler if delivery races queued cancellation.
    private final class Completion {
        var success: Bool?
    }
    private var identifier: String?
    private var completion: Completion?
    private var task: BGTask?
    private var latestFraction = 0.0
    private var latestMessage = L("Preparing your backup…")
    var didStart: (() -> Void)?
    var didExpire: (() -> Void)?

    var isGranted: Bool { task != nil }
    var isRequested: Bool { identifier != nil }

    init(_ purpose: Purpose = .backup) { self.purpose = purpose }

    /// Call only in response to a user starting or resuming transfers.
    /// Routine foreground polling must not submit user-visible system jobs.
    func request() -> String {
        guard #available(iOS 26.0, *) else {
            switch purpose {
            case .backup: return L("Background backup needs iOS 26 or later. Keep LifeDrive open on this iPhone.")
            case .downloads: return L("Background downloads need iOS 26 or later. Keep LifeDrive open on this iPhone.")
            case .files, .copies: return L("Background uploads need iOS 26 or later. Keep LifeDrive open on this iPhone.")
            case .trash: return L("Deleting in the background needs iOS 26 or later. Keep LifeDrive open on this iPhone.")
            case .changes: return L("Background changes need iOS 26 or later. Keep LifeDrive open on this iPhone.")
            }
        }
        if isRequested {
            return purpose == .backup ? L("Background backup is requested.") : waiting
        }
        let id = "uk.inoku.lifedrive." + identifierPrefix + UUID().uuidString
        let completion = Completion()
        identifier = id
        self.completion = completion
        latestFraction = 0
        latestMessage = preparing
        let purpose = purpose
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            Task { @MainActor in
                guard let self, self.identifier == id else {
                    Self.completeSession(task, uploadedAll: completion.success == true, purpose: purpose)
                    return
                }
                guard let continued = task as? BGContinuedProcessingTask else {
                    Self.completeSession(task, uploadedAll: false, purpose: purpose)
                    return
                }
                self.task = continued
                // Large photo libraries still need observable progress within
                // one large video's share of the overall pass.
                continued.progress.totalUnitCount = 1_000_000_000
                continued.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.identifier == id else { return }
                        self.finish(success: false)
                        self.didExpire?()
                    }
                }
                self.update(fraction: self.latestFraction, message: self.latestMessage)
                self.didStart?()
            }
        }
        guard registered else {
            identifier = nil
            self.completion = nil
            return foregroundOnly
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title,
                                                       subtitle: latestMessage)
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            return waiting
        } catch {
            identifier = nil
            self.completion = nil
            return foregroundOnly
        }
    }

    func update(fraction: Double, message: String) {
        // Never manufacture activity while waiting for a provider or network.
        // Progress advances only with checked items or node-confirmed bytes.
        latestFraction = max(latestFraction, min(0.999999999, max(0, fraction)))
        latestMessage = message
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Int64(latestFraction * Double(task.progress.totalUnitCount))
            task.updateTitle(title, subtitle: message)
        }
    }

    func finish(success: Bool) {
        let finished = task
        let requestedIdentifier = identifier
        completion?.success = success
        completion = nil
        // Release our ownership before notifying the scheduler. Cancelling an
        // already granted task can race its completion and surface a failure
        // even when the backup succeeded. Cancel only a request still queued.
        identifier = nil
        task = nil
        finished?.expirationHandler = nil
        if finished == nil, let requestedIdentifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: requestedIdentifier)
        }
        if let finished { Self.completeSession(finished, uploadedAll: success, purpose: purpose) }
    }

    private static func completeSession(_ task: BGTask, uploadedAll: Bool, purpose: Purpose) {
        if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
            if uploadedAll {
                continued.progress.completedUnitCount = continued.progress.totalUnitCount
            } else if purpose == .trash {
                // Nothing resumes a stopped deletion; what is left stays in Trash.
                continued.updateTitle(L("Emptying Trash stopped"), subtitle: L("The remaining items are still in Trash."))
            } else if case .changes(let title) = purpose {
                // Nor a stopped change: the items not reached are as they were.
                continued.updateTitle(title, subtitle: L("Stopped. The remaining items were not changed."))
            } else {
                continued.updateTitle(L("LifeDrive progress saved"), subtitle: L("Remaining files will resume later."))
            }
        }
        // The session has either transferred its files or saved its resume
        // state. End that work normally so iOS does not post a failure alert.
        // The caller alone records which files were actually confirmed;
        // pausing here never marks a file received or a source completed.
        task.setTaskCompleted(success: true)
    }
}
