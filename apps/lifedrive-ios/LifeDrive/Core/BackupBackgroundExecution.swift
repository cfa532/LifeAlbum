import BackgroundTasks
import Foundation

/// One user-started transfer session with durable checkpoints. iOS can expire
/// it or the user can cancel it; both stop the worker. A gracefully checkpointed
/// session is separate from whether every source item has been backed up.
@MainActor
final class BackupBackgroundExecution {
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

    /// Call only in response to enabling backup, choosing folders or Sync now.
    /// Routine foreground polling must not submit user-visible system jobs.
    func request() -> String {
        guard #available(iOS 26.0, *) else {
            return L("Background backup needs iOS 26 or later. Keep LifeDrive open on this iPhone.")
        }
        if isRequested { return L("Background backup is requested.") }
        let id = "uk.inoku.lifedrive.backup." + UUID().uuidString
        let completion = Completion()
        identifier = id
        self.completion = completion
        latestFraction = 0
        latestMessage = L("Preparing your backup…")
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            Task { @MainActor in
                guard let self, self.identifier == id else {
                    Self.completeSession(task, uploadedAll: completion.success == true)
                    return
                }
                guard let continued = task as? BGContinuedProcessingTask else {
                    Self.completeSession(task, uploadedAll: false)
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
            return L("Backup will continue while LifeDrive is open.")
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: L("LifeDrive backup"),
                                                       subtitle: latestMessage)
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            return L("Waiting for iOS to allow background backup.")
        } catch {
            identifier = nil
            self.completion = nil
            return L("Backup will continue while LifeDrive is open.")
        }
    }

    func update(fraction: Double, message: String) {
        // Never manufacture activity while waiting for a provider or network.
        // Progress advances only with checked items or node-confirmed bytes.
        latestFraction = max(latestFraction, min(0.999999999, max(0, fraction)))
        latestMessage = message
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Int64(latestFraction * Double(task.progress.totalUnitCount))
            task.updateTitle(L("LifeDrive backup"), subtitle: message)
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
        if let finished { Self.completeSession(finished, uploadedAll: success) }
    }

    private static func completeSession(_ task: BGTask, uploadedAll: Bool) {
        if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
            if uploadedAll {
                continued.progress.completedUnitCount = continued.progress.totalUnitCount
            } else {
                continued.updateTitle(L("LifeDrive progress saved"), subtitle: L("Remaining files will resume later."))
            }
        }
        // The session has either transferred its files or saved its resume
        // state. End that work normally so iOS does not post a failure alert.
        // AutoSync alone records whether the backup itself is up to date;
        // pausing here never marks a file received or a source completed.
        task.setTaskCompleted(success: true)
    }
}
