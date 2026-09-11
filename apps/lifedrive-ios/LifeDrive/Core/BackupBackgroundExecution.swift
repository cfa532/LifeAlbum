import BackgroundTasks
import Foundation

/// One user-started backup pass. This is a real iOS execution grant, not an
/// indefinite timer or a background-mode workaround. iOS may expire it and the
/// user may cancel its system progress UI; both must stop the worker.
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
    private var latestMessage = "Preparing your backup…"
    var didStart: (() -> Void)?
    var didExpire: (() -> Void)?

    var isGranted: Bool { task != nil }
    var isRequested: Bool { identifier != nil }

    /// Call only in response to enabling backup, choosing folders or Sync now.
    /// Routine foreground polling must not submit user-visible system jobs.
    func request() -> String {
        guard #available(iOS 26.0, *) else {
            return "Background backup needs iOS 26 or later. Keep LifeDrive open on this iPhone."
        }
        if isRequested { return "Background backup is requested." }
        let id = "uk.inoku.lifedrive.backup." + UUID().uuidString
        let completion = Completion()
        identifier = id
        self.completion = completion
        latestFraction = 0
        latestMessage = "Preparing your backup…"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            Task { @MainActor in
                guard let self, self.identifier == id else {
                    // The foreground pass may have finished before delivery.
                    // Preserve its actual result instead of inventing a failure.
                    task.setTaskCompleted(success: completion.success ?? false)
                    return
                }
                guard let continued = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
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
            return "Background backup could not start. Keep LifeDrive open and tap Sync now to retry."
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: "LifeDrive backup",
                                                       subtitle: latestMessage)
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            return "Waiting for iOS to allow background backup."
        } catch {
            identifier = nil
            self.completion = nil
            return "iOS could not allow background backup. Keep LifeDrive open and tap Sync now to retry."
        }
    }

    func update(fraction: Double, message: String) {
        // Never manufacture activity while waiting for a provider or network.
        // Progress advances only with checked items or node-confirmed bytes.
        latestFraction = max(latestFraction, min(0.999999999, max(0, fraction)))
        latestMessage = message
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Int64(latestFraction * Double(task.progress.totalUnitCount))
            task.updateTitle("LifeDrive backup", subtitle: message)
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
        if #available(iOS 26.0, *), let continued = finished as? BGContinuedProcessingTask, success {
            continued.progress.completedUnitCount = continued.progress.totalUnitCount
        }
        finished?.setTaskCompleted(success: success)
    }
}
