import SwiftUI
import UniformTypeIdentifiers

struct AutoSyncView: View {
    @ObservedObject var sync: AutoSync
    let nodeID: String
    @State private var consent: Source?
    @State private var choosingFolders = false
    @State private var requestingPhotos = false
    @Environment(\.openURL) private var openURL

    private enum Source: String, Identifiable {
        case photos, files
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Sync photos and videos", isOn: Binding(
                    get: { sync.photosEnabled },
                    set: { enabled in
                        if enabled { consent = .photos }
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
            } header: {
                Text("Photos")
            } footer: {
                Text("Copies existing and future allowed photos and videos, including iCloud originals and Live Photo videos. Original media may include location metadata.")
            }

            Section {
                Toggle("Sync selected folders", isOn: Binding(
                    get: { sync.filesEnabled },
                    set: { enabled in
                        if enabled { consent = .files }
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
                Button("Choose folders…") { choosingFolders = true }
            } header: {
                Text("Files")
            } footer: {
                Text("Includes files in selected folders and their subfolders. Hidden items, packages and symbolic links are skipped. Your phone does not grant access to every app’s files.")
            }

            Section {
                Toggle("Wi-Fi only", isOn: Binding(get: { sync.wifiOnly }, set: { sync.setWiFiOnly($0) }))
                Text(sync.status).font(.callout)
                if sync.isRunning { ProgressView() }
                if let date = sync.lastCompleted {
                    LabeledContent("Last completed") { Text(date, style: .relative) }
                }
                Button("Sync now") { sync.syncNow() }
                    .disabled(!sync.photosEnabled && !sync.filesEnabled)
            } footer: {
                Text("Sync checks every minute while LifeDrive is open and resumes when you return. Turning off Wi-Fi only allows cellular data. Cloud providers may need time to download originals.")
            }

            Section("Destination") {
                LabeledContent("Node", value: nodeID).font(.footnote)
                Text(sync.destination).font(.footnote).textSelection(.enabled)
                Text("Copies stay in your private drive. Changed files get new versions; sync never deletes originals or existing node copies. Turning sync off stops pending work; a copy already reaching the node may finish.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Auto sync")
        .confirmationDialog(consent == .photos ? "Enable photo sync?" : "Enable folder sync?",
                            isPresented: Binding(get: { consent != nil }, set: { if !$0 { consent = nil } }),
                            titleVisibility: .visible, presenting: consent) { source in
            Button("Agree and enable") {
                consent = nil
                if source == .photos {
                    requestingPhotos = true
                    Task {
                        await sync.setPhotos(true)
                        requestingPhotos = false
                    }
                } else {
                    sync.setFiles(true)
                    if sync.folders.isEmpty { choosingFolders = true }
                }
            }
            Button("Cancel", role: .cancel) { consent = nil }
        } message: { source in
            Text(source == .photos
                 ? "Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node \(nodeID) in \(sync.destination). You can turn this off anytime."
                 : "Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node \(nodeID) in \(sync.destination). You can remove folders or turn this off anytime.")
        }
        .fileImporter(isPresented: $choosingFolders, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): sync.addFolders(urls)
            case .failure(let error): sync.error = error.localizedDescription
            }
        }
        .alert("Auto sync", isPresented: Binding(get: { sync.error != nil }, set: { if !$0 { sync.error = nil } })) {
            Button("OK", role: .cancel) { sync.error = nil }
        } message: { Text(sync.error ?? "") }
    }
}
