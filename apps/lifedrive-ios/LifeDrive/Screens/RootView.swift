import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            switch model.stage {
            case .checking:
                ProgressView("Opening your LifeDrive…")
            case .unpaired:
                PairingView()
            case .ready:
                TabView {
                    NavigationStack { FilesView(parentPath: "/", title: "Files") }
                        .tabItem { Label("Files", systemImage: "folder") }
                    NavigationStack { InboxView() }
                        .tabItem { Label("Waiting", systemImage: "tray") }
                        .badge(model.pending.count)
                    NavigationStack { SharesView() }
                        .tabItem { Label("Sharing", systemImage: "link") }
                    NavigationStack { ScanView() }
                        .tabItem { Label("Scan", systemImage: "qrcode.viewfinder") }
                    NavigationStack { SettingsView() }
                        .tabItem { Label("Settings", systemImage: "gearshape") }
                }
            }
        }
        // One place to surface whatever the node last refused, so no screen has
        // to carry its own error banner.
        .alert("LifeDrive", isPresented: Binding(
            get: { model.message != nil },
            set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
}
