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
    @State private var help: HelpSection?

    private enum HelpSection: String, Identifiable {
        case photos, files
        var id: String { rawValue }
    }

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
                sectionHeader("Photos", help: .photos)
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
                sectionHeader("iOS Files", help: .files)
            }


            Section {
                Toggle("Wi-Fi only", isOn: Binding(get: { sync.wifiOnly }, set: { sync.setWiFiOnly($0) }))
                Text(sync.status).font(.callout)
                Text(sync.backgroundStatus).font(.footnote).foregroundStyle(.secondary)
                if sync.isRunning { ProgressView() }
                Button("Sync now") { sync.syncNow() }
                    .disabled(!sync.photosEnabled && !sync.filesEnabled)
            } footer: {
                Text("Photos and Files run independently, each oldest first. Photos use date taken; files use last modified date across your selected folders. Items without a date are checked first. On iOS 26 or later, enabling backup or tapping Sync now requests background execution for this backup pass. Once allowed, copying continues with the screen locked or another app open, with progress shown by iOS. iOS may delay or stop the job; force-quitting LifeDrive stops it. The updated node retains unfinished backup uploads for seven days without progress, so overnight pauses can resume from confirmed bytes. Files are first saved on your node, which finishes IPFS processing independently. Already received files are skipped. Automatic minute-by-minute checks run while LifeDrive is open. Turning off Wi-Fi only allows cellular data. Some source providers require the phone to be unlocked to prepare originals.")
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Sync now") { sync.syncNow() }
                    .disabled(!sync.photosEnabled && !sync.filesEnabled)
            }
        }
        .confirmationDialog(consentTitleText,
                            isPresented: Binding(get: { consent != nil }, set: { if !$0 { consent = nil } }),
                            titleVisibility: .visible, presenting: consent) { source in
            Button("Agree and enable") {
                guard consentScope == sync.scopeID else { consent = nil; return }
                consent = nil
                enable(source)
            }
            Button("Cancel", role: .cancel) { consent = nil }
        } message: { source in
            Text(consentMessage(source))
        }
        .fileImporter(isPresented: $choosingFolders, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard folderScope == sync.scopeID else { return }
            switch result {
            case .success(let urls):
                let expectedScope = folderScope
                Task {
                    guard expectedScope == sync.scopeID else { return }
                    await sync.addFolders(urls)
                }
            case .failure(let error): sync.error = error.localizedDescription
            }
        }
        .alert("Auto sync", isPresented: Binding(get: { sync.error != nil }, set: { if !$0 { sync.error = nil } })) {
            Button("OK", role: .cancel) { sync.error = nil }
        } message: { Text(sync.error ?? "") }
        .alert(help.map(helpTitle) ?? "",
               isPresented: Binding(get: { help != nil }, set: { if !$0 { help = nil } }),
               presenting: help) { _ in
            Button("OK", role: .cancel) {}
        } message: { section in
            Text(helpText(section))
        }
        .onChange(of: sync.scopeID) { _, _ in dismiss() }
    }

    @ViewBuilder
    private func sourceStatus(_ source: SyncSource) -> some View {
        let state = sync.sourceState(source)
        HStack {
            if state.isRunning { ProgressView() }
            Text(state.message)
                .font(.footnote)
                .foregroundStyle(Color.secondary)
        }
        BackupDateLabel(source: source, state: state)
        Text("Saved progress: \(state.savedCopies) file\(state.savedCopies == 1 ? "" : "s"). Upload percentages refer to the current file.")
            .font(.footnote).foregroundStyle(.secondary)
        if let date = state.lastCompleted {
            LabeledContent("Last completed") { Text(date, style: .relative) }
                .font(.footnote)
        }
    }

    private func sectionHeader(_ title: String, help section: HelpSection) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Button {
                help = section
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("About \(title)")
        }
    }

    private func helpTitle(_ section: HelpSection) -> String {
        switch section {
        case .photos: return "Photos"
        case .files: return "iOS Files"
        }
    }

    private func helpText(_ section: HelpSection) -> String {
        switch section {
        case .photos:
            return "Copies existing and future allowed photos and videos, including iCloud originals and Live Photo videos. Original media may include location metadata."
        case .files:
            return "Includes files in selected folders and their subfolders. Hidden items, packages and symbolic links are skipped. Your phone does not grant access to every app’s files."
        }
    }

    private var consentTitleText: String {
        guard let source = consent else { return "" }
        return consentTitle(source)
    }

    private func enable(_ source: SyncSource) {
        switch source {
        case .photos:
            requestingPhotos = true
            Task {
                await sync.setPhotos(true)
                requestingPhotos = false
            }
        case .files:
            sync.setFiles(true)
            if sync.folders.isEmpty { folderScope = sync.scopeID; choosingFolders = true }
        }
    }

    private func consentTitle(_ source: SyncSource) -> String {
        switch source {
        case .photos: return "Enable photo sync?"
        case .files: return "Enable folder sync?"
        }
    }

    private func consentMessage(_ source: SyncSource) -> String {
        switch source {
        case .photos:
            return "Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node \(nodeID) in \(sync.photosDestination). You can turn this off anytime."
        case .files:
            return "Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node \(nodeID) in \(sync.filesDestination). You can remove folders or turn this off anytime."
        }
    }
}

/// These are source dates, separate from the wall-clock time a scan completed.
struct BackupDateLabel: View {
    let source: SyncSource
    let state: SyncSourceState

    var body: some View {
        if let date = state.latestBackedUpDate {
            LabeledContent(source == .photos ? "Latest photo backed up" : "Latest file date backed up") {
                Text(date.formatted(date: .abbreviated, time: .shortened))
            }
            .font(.footnote)
        } else {
            Text("Oldest first · No dated items confirmed in this scan yet")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
