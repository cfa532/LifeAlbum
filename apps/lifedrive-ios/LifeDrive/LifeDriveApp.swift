import SwiftUI

@main
struct LifeDriveApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await model.start() }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    model.autoSync.setActive(phase == .active)
                    UIApplication.shared.isIdleTimerDisabled = phase == .active && model.autoSync.isRunning
                }
                .onReceive(model.autoSync.$isRunning) { running in
                    // Keep a foreground backup from cancelling itself through
                    // auto-lock. A granted background job also survives manual locking.
                    UIApplication.shared.isIdleTimerDisabled = scenePhase == .active && running
                }
        }
    }
}
