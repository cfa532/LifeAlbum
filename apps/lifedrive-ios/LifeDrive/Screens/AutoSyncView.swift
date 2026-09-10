import SwiftUI
import UniformTypeIdentifiers

struct AutoSyncView: View {
    @ObservedObject var sync: AutoSync
    @EnvironmentObject private var model: AppModel
    let nodeID: String
    @State private var consent: SyncSource?
    @State private var choosingFolders = false
    @State private var requestingPhotos = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var consentScope: UUID?
    @State private var folderScope: UUID?

    private var currentUserName: String {
        guard let profile = model.profile, !profile.displayName.isEmpty else { return sync.userName }
        return profile.displayName
    }

    var body: some View {
        Form {
            Section {
                Toggle("Sync photos and videos", isOn: Binding(
                    get: { sync.photosEnabled },
                    set: { enabled in
                        if enabled { consentScope = sync.scopeID; consent = .photos }
                        else { Task { await sync.setPhotos(false) } }
                    }))
                    .disabled(requestingPhotos)
                if sync.limitedPhotos {
                    Text("Only photos and videos allowed by your iPhone photo selection can sync.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Photo access in iPhone Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                sourceStatus(.photos)
            } header: {
                Text("Photos")
            } footer: {
                Text("Copies existing and future allowed photos and videos, including iCloud originals and Live Photo videos. Original media may include location metadata.")
            }

            Section {
                Toggle("Sync selected folders", isOn: Binding(
                    get: { sync.filesEnabled },
                    set: { enabled in
                        if enabled { consentScope = sync.scopeID; consent = .files }
                        else { sync.setFiles(false) }
                    }))
                ForEach(sync.folders) { folder in
                    HStack {
                        Label(folder.name, systemImage: "folder")
                        Spacer()
                        Button(role: .destructive) { sync.removeFolder(folder.id) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Stop syncing \(folder.name)")
                    }
                }
                Button("Choose folders…") { folderScope = sync.scopeID; choosingFolders = true }
                sourceStatus(.files)
            } header: {
                Text("Files")
            } footer: {
                Text("Includes files in selected folders and their subfolders. Hidden items, packages and symbolic links are skipped. Your phone does not grant access to every app’s files.")
            }

            Section {
                Toggle("Wi-Fi only", isOn: Binding(get: { sync.wifiOnly }, set: { sync.setWiFiOnly($0) }))
                Text(sync.status).font(.callout)
                if sync.isRunning { ProgressView() }
                Button("Sync now") { sync.syncNow() }
                    .disabled(!sync.photosEnabled && !sync.filesEnabled && !sync.wechatEnabled)
            } footer: {
                Text("Sync checks every minute while LifeDrive is open and resumes when you return. Turning off Wi-Fi only allows cellular data. Cloud providers may need time to download originals.")
            }

            Section("Destination") {
                LabeledContent("User", value: currentUserName)
                LabeledContent("This device", value: model.identity?.label ?? sync.deviceName)
                LabeledContent("Node", value: nodeID).font(.footnote)
                ForEach(SyncSource.allCases) { source in
                    LabeledContent(source.name, value: sync.sourceDestination(source))
                        .font(.footnote).textSelection(.enabled)
                }
                if sync.hasLegacyCopies {
                    Text("Earlier backups in iOS stay there. New copies go into the separate Photos and Files folders shown above.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("Copies stay in your private drive and can be opened by your other paired devices. Each device has its own sync folder and consent. Changed files get new versions; sync never deletes originals or existing node copies. Turning sync off here affects only this device; a copy already reaching the node may finish.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Auto sync")
        .confirmationDialog(consent == .photos ? "Enable photo sync?" : "Enable folder sync?",
                            isPresented: Binding(get: { consent != nil }, set: { if !$0 { consent = nil } }),
                            titleVisibility: .visible, presenting: consent) { source in
            Button("Agree and enable") {
                guard consentScope == sync.scopeID else { consent = nil; return }
                consent = nil
                if source == .photos {
                    requestingPhotos = true
                    Task {
                        await sync.setPhotos(true)
                        requestingPhotos = false
                    }
                } else {
                    sync.setFiles(true)
                    if sync.folders.isEmpty { folderScope = sync.scopeID; choosingFolders = true }
                }
            }
            Button("Cancel", role: .cancel) { consent = nil }
        } message: { source in
            Text(source == .photos
                 ? "Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node \(nodeID) in \(sync.photosDestination). You can turn this off anytime."
                 : "Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node \(nodeID) in \(sync.filesDestination). You can remove folders or turn this off anytime.")
        }
        .fileImporter(isPresented: $choosingFolders, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard folderScope == sync.scopeID else { return }
            switch result {
            case .success(let urls): sync.addFolders(urls)
            case .failure(let error): sync.error = error.localizedDescription
            }
        }
        .alert("Auto sync", isPresented: Binding(get: { sync.error != nil }, set: { if !$0 { sync.error = nil } })) {
            Button("OK", role: .cancel) { sync.error = nil }
        } message: { Text(sync.error ?? "") }
        .onChange(of: sync.scopeID) { _, _ in dismiss() }
    }

    @ViewBuilder
    private func sourceStatus(_ source: SyncSource) -> some View {
        let state = sync.sourceState(source)
        HStack {
            if state.isRunning { ProgressView() }
            Text(state.message)
                .font(.footnote)
                .foregroundStyle(state.failure == nil ? Color.secondary : Color.orange)
        }
        if let date = state.lastCompleted {
            LabeledContent("Last completed") { Text(date, style: .relative) }
                .font(.footnote)
        }
    }
}
