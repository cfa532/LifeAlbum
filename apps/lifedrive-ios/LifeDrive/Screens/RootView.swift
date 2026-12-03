import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var presentedSharedFile: SharedFileLink?
    @State private var approving: [String: HproseValue]?
    @State private var selectedTab: MainTab = .files
    @State private var syncedNavigationID = UUID()

    private enum MainTab: Hashable {
        case files, synced, sharing, settings
    }

    private var tabSelection: Binding<MainTab> {
        Binding(get: { selectedTab }, set: { tab in
            // A second tap on Synced returns from any pushed backup, folder,
            // trash, or settings screen. Switching tabs keeps its place.
            if tab == .synced && selectedTab == .synced {
                syncedNavigationID = UUID()
            }
            selectedTab = tab
        })
    }

    private func approvalMessage(_ request: [String: HproseValue]) -> String {
        let label = request["label"]?.stringValue ?? L("New device")
        let code = request["verification_code"]?.stringValue ?? ""
        return L("“{0}” is asking to use your drive. Approve only if it shows the match code {1}.", label, code)
    }

    /// The first device waiting for approval, when this device may approve it.
    private var pendingApproval: [String: HproseValue]? {
        guard model.stage == .ready, !model.pairing, model.identity?.household?.manager == true else { return nil }
        return model.pendingDevices.first
    }

    var body: some View {
        Group {
            switch model.stage {
            case .checking:
                ProgressView(L("Opening your LifeDrive…"))
            case .unpaired, .ready:
                // An unpaired phone gets these same tabs rather than a locked
                // setup screen. They are empty until it is paired -- every model
                // call returns early without a client -- but someone deciding
                // whether to accept an invitation can see what they are being
                // offered, and dismissing the setup sheet no longer leaves them
                // with nowhere to go.
                TabView(selection: tabSelection) {
                    NavigationStack { FilesView(parentPath: "/", title: L("Files"), isRoot: true) }
                        .tabItem { Label(L("Files"), systemImage: "folder") }
                        .tag(MainTab.files)
                    SyncedAppsView(sync: model.autoSync)
                        .id(syncedNavigationID)
                        .tabItem { Label(L("Synced devices"), systemImage: "square.stack.3d.up") }
                        .tag(MainTab.synced)
                    NavigationStack { SharingView() }
                        .tabItem { Label(L("Sharing"), systemImage: "arrow.left.arrow.right") }
                        .tag(MainTab.sharing)
                        .badge(model.pending.count)
                    NavigationStack { SettingsView() }
                        .tabItem { Label(L("Settings"), systemImage: "gearshape") }
                        .tag(MainTab.settings)
                }.id(model.contentGeneration)
            }
        }
        // Setup opens by itself on an unpaired phone, because pairing is what
        // that phone is for, but it is a sheet rather than the only screen:
        // close it to look around, and an empty page or Settings -> Set up
        // users brings it back, as on Android. Driven by the stage so a
        // completed pairing closes it.
        .sheet(isPresented: $model.pairing, onDismiss: {
            presentedSharedFile = model.sharedFileLink
            // A completed pairing opens Auto sync, which asks to sync photos and videos.
            if model.offerPhotoSync && model.sharedFileLink == nil { model.showBackupSettings = true }
        }) { PairingView().alert(model) }
        .sheet(isPresented: Binding(get: { model.showBackupSettings && model.stage == .ready },
                                    set: { model.showBackupSettings = $0 })) {
            NavigationStack {
                AutoSyncView(sync: model.autoSync, nodeID: model.identity?.nodeID ?? "")
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button(L("Done")) { model.showBackupSettings = false }
                    } }
            }
        }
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
        .alert(model, while: !model.pairing && !model.mediaViewerPresented)
        // A device waiting for approval, and a toast for things that finished
        // and got out of the way.
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let request = pendingApproval {
                    ApprovalButton(request: request) { approving = request }
                }
                NetworkDownloadStatusView()
                if let toast = model.toast { ToastLabel(text: toast) }
            }
        }
        .animation(.snappy, value: model.toast)
        .animation(.snappy, value: pendingApproval?["request_id"]?.stringValue)
        // A conversion the node could not finish stays until the person dismisses it.
        .alert(L("Convert to MP4"),
               isPresented: Binding(get: { model.message == nil && !model.pairing && !model.mediaViewerPresented && !model.conversionFailures.isEmpty },
                                    set: { _ in }),
               presenting: model.conversionFailures.first) { failure in
            Button(L("OK"), role: .cancel) { model.dismissConversionFailure(failure) }
        } message: { failure in
            Text(L("Your node could not convert {0} to MP4.", failure.name) + "\n\n" + L(failure.error))
        }
        .alert(L("Approve this device?"),
               isPresented: Binding(get: { approving != nil }, set: { if !$0 { approving = nil } }),
               presenting: approving) { request in
            Button(L("Approve")) { Task { await model.approveDevice(request) } }
            Button(L("Not now"), role: .cancel) {}
        } message: { request in
            Text(approvalMessage(request))
        }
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
        alert(L("LifeDrive"), isPresented: Binding(
            get: { enabled && model.message != nil },
            set: { if !$0 { model.message = nil } })) {
            Button(L("OK"), role: .cancel) { model.message = nil }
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
                Label(L("Not connected"), systemImage: "externaldrive.badge.xmark")
            } description: {
                Text(message)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A device waiting for approval, floated over every page of a device manager
/// so the request is seen wherever the app is, not only in My devices.
private struct ApprovalButton: View {
    let request: [String: HproseValue]
    let action: () -> Void

    private var label: String { request["label"]?.stringValue ?? L("new device") }
    private var code: String { request["verification_code"]?.stringValue ?? "" }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "person.badge.shield.checkmark.fill")
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Approve {0}", label))
                        .font(.headline)
                        .lineLimit(1)
                    Text(L("Match code {0}", code))
                        .font(.subheadline.monospaced())
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .foregroundStyle(.white)
            .background(Color.accentColor, in: Capsule())
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.bottom, 72)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityHint(L("Shows the match code to confirm before approving"))
    }
}

private struct NodeOfflineBar: ViewModifier {
    @ObservedObject private var connection = NodeConnection.shared
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if connection.offline {
                HStack(spacing: 12) {
                    Image(systemName: "wifi.slash")
                        .accessibilityHidden(true)
                    Text(L("Offline"))
                }
                .font(.footnote)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .foregroundStyle(.secondary)
                .background(Color(uiColor: .secondarySystemBackground), ignoresSafeAreaEdges: [])
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
            }
        }
    }
}
extension View {
    func nodeOfflineBar() -> some View { modifier(NodeOfflineBar()) }
}

/// Pull-to-refresh whose spinner ends when the screen goes away; the refresh
/// itself runs to completion. iOS stops the system refresh spinner's animation
/// when its screen leaves the window and does not restart it on return, so a
/// refresh still running after a tab switch showed a frozen spinner until it
/// finished, which on a busy node takes minutes. Ending the wait while the
/// screen is away leaves the list without a spinner when it comes back.
private struct RefreshableWhileVisible: ViewModifier {
    let action: @MainActor () async -> Void
    @State private var wait = RefreshWait()
    func body(content: Content) -> some View {
        content
            .refreshable { await wait.run(action) }
            .onDisappear { wait.end() }
    }
}

@MainActor private final class RefreshWait {
    private var pending: CheckedContinuation<Void, Never>?
    private var generation = 0

    func run(_ action: @escaping @MainActor () async -> Void) async {
        generation += 1
        let mine = generation
        await withCheckedContinuation { continuation in
            pending = continuation
            Task { @MainActor in
                await action()
                // A later pull owns the spinner now; only end this pull's wait.
                if self.generation == mine { self.end() }
            }
        }
    }

    func end() {
        pending?.resume()
        pending = nil
    }
}

extension View {
    func refreshableWhileVisible(_ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(RefreshableWhileVisible(action: action))
    }
}
