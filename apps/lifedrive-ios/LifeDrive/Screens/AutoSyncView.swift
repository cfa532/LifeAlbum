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
    @State private var showInFiles = false
    @State private var filesBusy = true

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
                    Label("Only selected photos can sync", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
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
                HStack {
                    Text(sync.status)
                    Spacer()
                    if sync.isRunning { ProgressView() }
                }
                // Adds LifeDrive as a location in Apple's Files app. A stopped
                // background backup still shows in the status line above.
                if let credential = model.identity?.household {
                    Toggle("Show LifeDrive in Apple Files", isOn: Binding(get: { showInFiles }, set: { value in
                        filesBusy = true
                        Task {
                            do {
                                try await FilesIntegration.shared.setEnabled(value, credential: credential)
                                showInFiles = value
                            } catch {
                                sync.error = error.localizedDescription
                                showInFiles = await FilesIntegration.shared.enabled(for: credential)
                            }
                            filesBusy = false
                        }
                    }))
                    .disabled(filesBusy)
                    .task {
                        showInFiles = await FilesIntegration.shared.enabled(for: credential)
                        filesBusy = false
                    }
                }
            }

            Section("Destination") {
                LabeledContent("User", value: currentUserName)
                LabeledContent("This device", value: model.identity?.label ?? sync.deviceName)
                LabeledContent("Node", value: nodeID)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                ForEach(SyncSource.allCases) { source in
                    LabeledContent(source.name, value: sync.sourceDestination(source))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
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
        LabeledContent("Status") {
            HStack {
                if state.isRunning { ProgressView() }
                Text(state.message)
            }
        }
        BackupDateLabel(source: source, state: state)
        LabeledContent("Saved", value: "\(state.savedCopies)")
        if let date = state.lastCompleted {
            LabeledContent("Last completed") { Text(date, style: .relative) }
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
            return "Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node \(nodeID) in \(sync.photosDestination). Sync never deletes originals. You can turn this off anytime."
        case .files:
            return "Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node \(nodeID) in \(sync.filesDestination). Sync never deletes originals. You can remove folders or turn this off anytime."
        }
    }
}

/// These are source dates, separate from the wall-clock time a scan completed.
struct BackupDateLabel: View {
    let source: SyncSource
    let state: SyncSourceState

    var body: some View {
        // A row at the same size as every other row: this is the one fact a
        // person opens this screen to read, not a caption under it.
        LabeledContent(source == .photos ? "Latest photo backed up" : "Latest file backed up") {
            if let date = state.latestBackedUpDate {
                Text(date.formatted(date: .abbreviated, time: .shortened))
            } else {
                Text("Nothing yet").foregroundStyle(.secondary)
            }
        }
    }
}
