import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var presentedSharedFile: SharedFileLink?

    var body: some View {
        Group {
            switch model.stage {
            case .checking:
                ProgressView("Opening your LifeDrive…")
            case .unpaired, .ready:
                // An unpaired phone gets these same tabs rather than a locked
                // setup screen. They are empty until it is paired -- every model
                // call returns early without a client -- but someone deciding
                // whether to accept an invitation can see what they are being
                // offered, and dismissing the setup sheet no longer leaves them
                // with nowhere to go.
                TabView {
                    NavigationStack { FilesView(parentPath: "/", title: "Files", isRoot: true) }
                        .tabItem { Label("Files", systemImage: "folder") }
                    SyncedAppsView(sync: model.autoSync)
                        .tabItem { Label("Synced", systemImage: "square.stack.3d.up") }
                    NavigationStack { SettingsView() }
                        .tabItem { Label("Settings", systemImage: "gearshape") }
                }
            }
        }
        // Setup opens by itself on an unpaired phone, because pairing is what
        // that phone is for, but it is a sheet rather than the only screen:
        // close it to look around, and an empty page or Settings -> Set up
        // users brings it back, as on Android. Driven by the stage so a
        // completed pairing closes it.
        .sheet(isPresented: $model.pairing, onDismiss: {
            presentedSharedFile = model.sharedFileLink
        }) { PairingView().alert(model) }
        .fullScreenCover(item: $presentedSharedFile, onDismiss: {
            model.sharedFileLink = nil
        }) { link in
            SharedFileView(link: link).id(link.id).environmentObject(model)
        }
        .onChange(of: model.sharedFileLink) { _, link in
            if model.pairing && link != nil {
                // Wait for setup to finish dismissing before presenting a
                // recipient view. SwiftUI cannot present both at once.
                model.pairing = false
            } else {
                presentedSharedFile = link
            }
        }
        .onChange(of: model.stage) { _, stage in
            model.pairing = stage == .unpaired && model.sharedFileLink == nil
        }
        // One place to surface whatever the node last refused, so no screen has
        // to carry its own error banner. The sheet carries its own copy and this
        // one stands down while it is up: an alert attached behind a sheet never
        // appears, and a refused invitation is the one message that must be
        // read on the screen that caused it.
        .alert(model, while: !model.pairing)
        // A toast, for things that finished and got out of the way.
        .overlay(alignment: .bottom) {
            if let toast = model.toast { ToastLabel(text: toast) }
        }
        .animation(.snappy, value: model.toast)
    }
}

/// The toast capsule. Full-screen viewers draw their own copy, because a
/// full-screen cover hides this screen's.
struct ToastLabel: View {
    let text: String

    var body: some View {
        Text(text)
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

private extension View {
    /// The node's last refusal, shown wherever it can actually be seen.
    ///
    /// `enabled` exists only so two of these can share one `model.message`
    /// without both firing: the setup sheet's copy wins while the sheet is up,
    /// because SwiftUI will not present an alert from a view a sheet covers.
    func alert(_ model: AppModel, while enabled: Bool = true) -> some View {
        alert("LifeDrive", isPresented: Binding(
            get: { enabled && model.message != nil },
            set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
}

/// What an empty page says on a phone that is not paired. Tapping anywhere on
/// it opens setup again, as Android's "Not connected" state does.
struct NotConnectedView: View {
    @EnvironmentObject private var model: AppModel
    let message: String

    var body: some View {
        Button {
            model.pairing = true
        } label: {
            ContentUnavailableView {
                Label("Not connected", systemImage: "externaldrive.badge.xmark")
            } description: {
                Text(message)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
