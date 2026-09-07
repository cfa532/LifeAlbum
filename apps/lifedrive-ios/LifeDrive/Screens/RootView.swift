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
                // Two destinations, not five. Sharing is done from the item you
                // are sharing, so a tab for it was a place to look rather than a
                // thing to do; what is waiting, the links, the trash and the
                // scanner all live in the files menu, where the web client keeps
                // their equivalents.
                TabView {
                    NavigationStack { FilesView(parentPath: "/", title: "Files", isRoot: true) }
                        .tabItem { Label("Files", systemImage: "folder") }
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
        // A toast, for things that finished and got out of the way.
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Text(toast)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 6, y: 2)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 68)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.toast)
    }
}
