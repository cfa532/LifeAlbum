import SwiftUI

@main
struct LifeDriveApp: App {
    @UIApplicationDelegateAdaptor(BackupAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @StateObject private var playback = MediaPlaybackActivity.shared
    @Environment(\.scenePhase) private var scenePhase

    private var checkingBackup: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--wechat-backup-check-") || $0 == "--heic-preview-checks" }
#else
        false
#endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await model.start() }
                .onOpenURL { url in
                    if url.isFileURL {
                        model.openedDocument(at: url)
                    } else if let link = SharedFileLink(url: url) {
                        model.sharedFileLink = link
                    }
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL, let link = SharedFileLink(url: url) {
                        model.sharedFileLink = link
                    }
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { model.setForegroundActive(true) }
                    else if phase == .background { model.setForegroundActive(false) }
                    model.autoSync.setActive(phase == .active)
                    UIApplication.shared.isIdleTimerDisabled = phase == .active && (model.autoSync.isRunning || playback.isPlaying || checkingBackup)
                }
                .onReceive(model.autoSync.$isRunning) { running in
                    // Keep a foreground backup from cancelling itself through
                    // auto-lock. A granted background job also survives manual locking.
                    UIApplication.shared.isIdleTimerDisabled = scenePhase == .active && (running || playback.isPlaying || checkingBackup)
                }
                .onReceive(playback.$isPlaying) { playing in
                    UIApplication.shared.isIdleTimerDisabled = scenePhase == .active && (model.autoSync.isRunning || playing || checkingBackup)
                }
        }
    }
}
