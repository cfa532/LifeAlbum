import BackgroundTasks
import UIKit
import UserNotifications
import Photos

@MainActor
final class BackupPhotoObserver: NSObject, PHPhotoLibraryChangeObserver {
    private let changed: () -> Void
    private var registered = false
    init(_ changed: @escaping () -> Void) { self.changed = changed }
    func setEnabled(_ enabled: Bool) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let allowed = enabled && (status == .authorized || status == .limited)
        guard allowed != registered else { return }
        registered = allowed
        if allowed {
            PHPhotoLibrary.shared().register(self)
        } else {
            PHPhotoLibrary.shared().unregisterChangeObserver(self)
        }
    }
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            guard let self, self.registered else { return }
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard status == .authorized || status == .limited else {
                self.changed() // Preserve the consent-revocation path.
                return
            }
            // This is only a wakeup signal. The persisted Photos journal
            // filters asset changes without retaining a full-library fetch.
            self.changed()
        }
    }
    deinit { if registered { PHPhotoLibrary.shared().unregisterChangeObserver(self) } }
}

/// Registered during application launch, independently of SwiftUI view tasks.
@MainActor
final class BackupAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundBackupScheduler.shared.register()
        UNUserNotificationCenter.current().delegate = self
        BackupUploadTransport.shared.reconnect()
        BackupUploadTransport.networkDownloads.reconnect()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier == BackupUploadTransport.networkIdentifier {
            BackupUploadTransport.networkDownloads.reconnect(completion: completionHandler)
            Task {
                await AppModel.shared.start()
                NetworkDownloadManager.shared.resume(model: .shared)
            }
            return
        }
        guard identifier == BackupUploadTransport.identifier else { completionHandler(); return }
        BackupUploadTransport.shared.reconnect(completion: completionHandler)
        // Ask for another processing opportunity; transfer delivery itself does
        // not grant unlimited time to enumerate a library and start more work.
        BackgroundBackupScheduler.shared.requestSoon()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                           withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()
        Task { @MainActor in
            if response.notification.request.identifier == BackupReminders.identifier,
               response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                await AppModel.shared.start()
                if response.notification.request.content.userInfo["scope"] as? String == AppModel.shared.autoSync.reminderScope {
                    AppModel.shared.showBackupSettings = true
                }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The app is already open; do not ask the user to open it again.
        completionHandler([])
    }
}

@MainActor
final class BackgroundBackupScheduler {
    static let shared = BackgroundBackupScheduler()
    static let identifier = "uk.inoku.lifedrive.backup-check"
    private var enabled: Bool?
    private var activeTask: BGTask?
    private var startup: Task<Void, Never>?
    private var idleDeadline: Task<Void, Never>?
    private var scheduling: Task<Void, Never>?
    private var revision = 0

    func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
            Task { @MainActor in self.handle(task) }
        }
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        schedule(after: 60 * 60)
    }

    func requestSoon() {
        // A background URLSession launch may arrive before identity restoration.
        Task {
            await AppModel.shared.start()
            if enabled == true { schedule(after: 15 * 60, replace: true) }
        }
    }

    func resumeAfterPause(at date: Date) {
        schedule(after: max(0, date.timeIntervalSinceNow), replace: true, postpone: true)
    }

    private func schedule(after delay: TimeInterval, replace: Bool = false, postpone: Bool = false) {
        revision += 1
        let expected = revision
        scheduling?.cancel()
        scheduling = Task {
            guard enabled == true else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
                return
            }
            let pending = await BGTaskScheduler.shared.pendingTaskRequests()
            guard expected == revision, !Task.isCancelled, enabled == true else { return }
            let date = Date().addingTimeInterval(delay)
            if let existing = pending.first(where: { $0.identifier == Self.identifier }) {
                if !replace || (!postpone && (existing.earliestBeginDate ?? .distantPast) <= date) { return }
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
            }
            let request = BGProcessingTaskRequest(identifier: Self.identifier)
            request.requiresNetworkConnectivity = true
            request.requiresExternalPower = false
            request.earliestBeginDate = date
            do {
                try BGTaskScheduler.shared.submit(request)
                AppModel.shared.autoSync.backgroundSchedulingAvailable()
            }
            catch { AppModel.shared.autoSync.backgroundSchedulingUnavailable() }
        }
    }

    private func handle(_ task: BGTask) {
        guard activeTask == nil else { task.setTaskCompleted(success: false); return }
        activeTask = task
        // Count startup and provider metadata waits in the idle budget too.
        // Real pending work removes this limit; an unchanged/offline library
        // must not retain a processing grant until iOS eventually expires it.
        idleDeadline = Task {
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            guard self.activeTask === task else { return }
            self.startup?.cancel()
            AppModel.shared.autoSync.cancelScheduledBackup()
            self.finish(task, success: false)
        }
        task.expirationHandler = {
            Task { @MainActor in
                guard self.activeTask === task else { return }
                self.startup?.cancel()
                AppModel.shared.autoSync.cancelScheduledBackup()
                self.finish(task, success: false)
            }
        }
        startup = Task {
            await AppModel.shared.start()
            guard !Task.isCancelled, activeTask === task else { return }
            // Persist a successor before doing work so process termination does
            // not silently end automatic checks.
            schedule(after: 6 * 60 * 60)
            await scheduling?.value
            guard !Task.isCancelled, activeTask === task else { return }
            AppModel.shared.autoSync.beginScheduledBackup { success in
                self.finish(task, success: success)
            }
        }
    }

    func backupWorkDetected() {
        idleDeadline?.cancel()
        idleDeadline = nil
    }

    private func finish(_ task: BGTask, success: Bool) {
        guard activeTask === task else { return }
        idleDeadline?.cancel()
        idleDeadline = nil
        task.expirationHandler = nil
        activeTask = nil
        startup = nil
        task.setTaskCompleted(success: success)
        // Do not turn an offline node or inaccessible provider into repeated
        // overnight wakeups. User actions and transfer delivery can request an
        // earlier opportunity when there is a reason to try again.
        if enabled == true { schedule(after: 6 * 60 * 60, replace: true) }
    }
}

@MainActor
final class BackupReminders {
    static let identifier = "lifedrive.backup-reminder"
    private struct Configuration: Equatable {
        let scope: String
        let days: Int
        let checkedAt: Date?
    }
    private var configured = false
    private var configuration: Configuration?
    private var update: Task<Void, Never>?

    func configure(scope: String?, days: Int, checkedAt: Date?, enabled: Bool) {
        let next = scope.flatMap { enabled && [1, 3, 7].contains(days) ? Configuration(scope: $0, days: days, checkedAt: checkedAt) : nil }
        guard !configured || configuration != next else { return }
        configured = true
        configuration = next
        // Serialize notification mutations across consent/account changes, so
        // an older suspended add cannot resurrect a cancelled reminder.
        let previous = update
        update = Task {
            await previous?.value
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            if let next, let saved = pending.first(where: { $0.identifier == Self.identifier }),
               saved.content.userInfo["scope"] as? String == next.scope,
               saved.content.userInfo["days"] as? Int == next.days,
               saved.content.userInfo["checkedAt"] as? Double == (next.checkedAt?.timeIntervalSince1970 ?? 0) {
                return // Opening the app alone must not postpone a reminder.
            }
            center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
            center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
            guard let next else { return }
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = L("Check your backup")
            content.body = L("Open LifeDrive to check for new photos and finish your backup.")
            content.sound = .default
            content.userInfo = ["scope": next.scope, "days": next.days, "checkedAt": next.checkedAt?.timeIntervalSince1970 ?? 0]
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Double(next.days) * 86400, repeats: true)
            do { try await center.add(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: trigger)) }
            catch { AppModel.shared.autoSync.reminderSchedulingFailed() }
        }
    }
}
