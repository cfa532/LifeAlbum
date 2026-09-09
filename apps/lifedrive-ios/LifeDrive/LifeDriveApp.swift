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
                }
        }
    }
}
