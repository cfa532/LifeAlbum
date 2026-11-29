import SwiftUI
import UniformTypeIdentifiers

struct AutoSyncView: View {
    @ObservedObject var sync: AutoSync
    @EnvironmentObject private var model: AppModel
    let nodeID: String
    @State private var consent: SyncSource?
    @State private var choosingFolders = false
    @State private var requestingPhotos = false
    @State private var changingWeChat = false
    @State private var changingLine = false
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
                Toggle(L("Sync photos and videos"), isOn: Binding(
                    get: { sync.photosEnabled },
                    set: { enabled in
                        if enabled { consentScope = sync.scopeID; consent = .photos }
                        else { Task { await sync.setPhotos(false) } }
                    }))
                    .disabled(requestingPhotos)
                if sync.limitedPhotos {
                    Label(L("Only selected photos can sync"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Button(L("Photo access in iPhone Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                sourceStatus(.photos)
            } header: {
                sectionHeader(L("Photos"), help: .photos)
            }

            Section {
                Toggle(L("Sync selected folders"), isOn: Binding(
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
                        .accessibilityLabel(L("Stop syncing {0}", folder.name))
                    }
                }
                Button(L("Choose folders…")) { folderScope = sync.scopeID; choosingFolders = true }
                sourceStatus(.files)
            } header: {
                sectionHeader(L("iOS Files"), help: .files)
            }


            Section {
                Toggle(isOn: Binding(get: { model.weChatShown }, set: { visible in
                    changingWeChat = true
                    Task {
                        do { try await model.setWeChatVisible(visible) }
                        catch is CancellationError { }
                        catch { sync.error = error.localizedDescription }
                        changingWeChat = false
                    }
                })) {
                    HStack(spacing: 8) {
                        Text(L("WeChat"))
                        if changingWeChat { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(changingWeChat || model.hasWeChatArchive || model.identity?.household == nil)

                Toggle(isOn: Binding(get: { model.lineShown }, set: { visible in
                    changingLine = true
                    Task {
                        do { try await model.setLineVisible(visible) }
                        catch is CancellationError { }
                        catch { sync.error = error.localizedDescription }
                        changingLine = false
                    }
                })) {
                    HStack(spacing: 8) {
                        Text(L("LINE"))
                        if changingLine { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(changingLine || model.hasLineArchive || model.identity?.household == nil)
            } header: { Text(L("Chat backup")) } footer: {
                Text(L("Show WeChat or LINE in Synced. Backup stays off until you enable it there."))
            }

            Section {
                Toggle(L("Wi-Fi only"), isOn: Binding(get: { sync.wifiOnly }, set: { sync.setWiFiOnly($0) }))
            } header: {
                Text(L("Auto sync on"))
                    .textCase(nil)
            }

            Section(L("Destination")) {
                LabeledContent(L("User"), value: currentUserName)
                LabeledContent(L("This device"), value: model.identity?.label ?? sync.deviceName)
                LabeledContent(L("Node"), value: model.nodeLabel ?? nodeID)
                    .lineLimit(1).truncationMode(.middle)
                    .copyNodeIDOnLongPress(nodeID)
                ForEach(SyncSource.allCases) { source in
                    LabeledContent(source.name, value: sync.sourceDestination(source))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
        }
        .navigationTitle(L("Auto sync"))
        .navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .onAppear {
            // Opened by a completed pairing: ask once, with the usual consent.
            if model.offerPhotoSync {
                model.offerPhotoSync = false
                if !sync.photosEnabled { consentScope = sync.scopeID; consent = .photos }
            }
        }
        .confirmationDialog(consentTitleText,
                            isPresented: Binding(get: { consent != nil }, set: { if !$0 { consent = nil } }),
                            titleVisibility: .visible, presenting: consent) { source in
            Button(L("Agree and enable")) {
                guard consentScope == sync.scopeID else { consent = nil; return }
                consent = nil
                enable(source)
            }
            Button(L("Cancel"), role: .cancel) { consent = nil }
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
        .alert(L("Auto sync"), isPresented: Binding(get: { sync.error != nil }, set: { if !$0 { sync.error = nil } })) {
            Button(L("OK"), role: .cancel) { sync.error = nil }
        } message: { Text(sync.error ?? "") }
        .alert(help.map(helpTitle) ?? "",
               isPresented: Binding(get: { help != nil }, set: { if !$0 { help = nil } }),
               presenting: help) { _ in
            Button(L("OK"), role: .cancel) {}
        } message: { section in
            Text(helpText(section))
        }
        .onChange(of: sync.scopeID) { _, _ in dismiss() }
    }

    @ViewBuilder
    private func sourceStatus(_ source: SyncSource) -> some View {
        let state = sync.sourceState(source)
        LabeledContent(L("Status")) {
            HStack {
                if state.isRunning { ProgressView() }
                Text(state.message)
            }
        }
        BackupDateLabel(source: source, state: state)
        LabeledContent(L("Saved"), value: "\(state.savedCopies)")
        if let date = state.lastCompleted {
            LabeledContent(L("Last completed")) { Text(date, style: .relative) }
        }
    }

    private func sectionHeader(_ title: String, help section: HelpSection) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Button {
                help = section
            } label: {
                Image(systemName: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel(L("About {0}", title))
        }
    }

    private func helpTitle(_ section: HelpSection) -> String {
        switch section {
        case .photos: return L("Photos")
        case .files: return L("iOS Files")
        }
    }

    private func helpText(_ section: HelpSection) -> String {
        switch section {
        case .photos:
            return L("Copies existing and future allowed photos and videos, including iCloud originals and Live Photo videos. Original media may include location metadata.")
        case .files:
            return L("Includes files in selected folders and their subfolders. Hidden items, packages and symbolic links are skipped. Your phone does not grant access to every app’s files.")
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
        case .photos: return L("Enable photo sync?")
        case .files: return L("Enable folder sync?")
        }
    }

    private func consentMessage(_ source: SyncSource) -> String {
        switch source {
        case .photos:
            return L("Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node {0} in {1}. Sync never deletes originals. You can turn this off anytime.", model.nodeLabel ?? nodeID, sync.photosDestination)
        case .files:
            return L("Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node {0} in {1}. Sync never deletes originals. You can remove folders or turn this off anytime.", model.nodeLabel ?? nodeID, sync.filesDestination)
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
        LabeledContent(source == .photos ? L("Latest photo backed up") : L("Latest file backed up")) {
            if let date = state.latestBackedUpDate {
                Text(date.formatted(date: .abbreviated, time: .shortened))
            } else {
                Text(L("Nothing yet")).foregroundStyle(.secondary)
            }
        }
    }
}
