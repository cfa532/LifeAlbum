import SwiftUI
import UniformTypeIdentifiers

struct SyncedAppsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var sync: AutoSync

    private var apps: [SyncAppEntry] {
        SyncArchives.apps(in: model.backupObjects, currentDeviceRoot: sync.destination)
    }

    private var appList: some View {
        List {
            ForEach(apps) { app in
                NavigationLink {
                    SyncAppBackupsView(directory: app.directory, sync: sync)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name)
                            Text(app.archives.isEmpty ? L("No backups listed") : L("{0} backup folder{1}", app.archives.count, app.archives.count == 1 ? "" : "s"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: app.systemImage).foregroundStyle(Color.accentColor)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.identity == nil {
                    NotConnectedView(message: L("Tap here to connect to your node and browse your synced files."))
                } else {
                    appList
                }
            }
            .navigationTitle(L("Synced"))
            .navigationBarTitleDisplayMode(.inline)
            .nodeOfflineBar()
            .refreshable { await model.refreshBackups() }
            .task { await model.refreshBackups(automatically: true) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { TrashView(backups: true) } label: {
                        Label(L("Backup Trash"), systemImage: "trash")
                    }
                }
                if let identity = model.identity {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            AutoSyncView(sync: sync, nodeID: identity.nodeID)
                        } label: {
                            Label(L("Auto sync settings"), systemImage: "gearshape")
                        }
                    }
                }
            }
        }
        // Pushed archive paths belong to this exact account/device scope.
        .id(sync.scopeID)
    }
}

private struct SyncAppBackupsView: View {
    let directory: String
    @ObservedObject var sync: AutoSync
    @EnvironmentObject private var model: AppModel
    @State private var deleting: SyncAppArchive?
    @State private var enablingSource: SyncSource?
    @State private var enableScope: UUID?
    @State private var choosingFolders = false
    @State private var requestingPhotos = false

    private var app: SyncAppEntry {
        SyncArchives.apps(in: model.backupObjects, currentDeviceRoot: sync.destination)
            .first { $0.directory == directory } ?? SyncAppEntry(directory: directory, archives: [])
    }

    var body: some View {
        List {
            if let source = app.source {
                Section {
                    BackupDateLabel(source: source, state: sync.sourceState(source))
                    LabeledContent(L("Status")) {
                        HStack {
                            Text(sync.sourceState(source).message)
                            if source == .photos ? !sync.photosEnabled : !sync.filesEnabled {
                                Button(L("Turn on")) {
                                    enableScope = sync.scopeID
                                    enablingSource = source
                                }
                                .buttonStyle(.borderless)
                                .disabled(requestingPhotos)
                            }
                        }
                    }
                } header: {
                    // Where the backup is looked at, rather than in its settings.
                    // While a pass runs, the shared status carries whichever
                    // source reported last ("iOS Files: …" on the Photos page),
                    // so it shows only once both are done; the Status row below
                    // is this source's own progress.
                    HStack(spacing: 8) {
                        if sync.isRunning {
                            Text(L("Syncing…"))
                            ProgressView()
                        } else {
                            Text(sync.status)
                        }
                    }
                    .textCase(nil)
                } footer: {
                    Text(L("Your node automatically saves and shares new backups with your other nodes."))
                }
            }
            if app.archives.isEmpty {
                ContentUnavailableView {
                    Label(L("No {0} backups listed", app.name), systemImage: app.systemImage)
                } description: {
                    Text(L("Pull to refresh copies saved on your node. To start copying from this phone, open Auto sync in Settings."))
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(app.archives) { archive in
                        NavigationLink {
                            FilesView(parentPath: archive.path, title: app.name, area: .backup(archive.path))
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(deviceName(archive.deviceRoot))
                                    Text(archive.deviceRoot == sync.destination ? L("This device") :
                                            archive.isLegacy ? L("Earlier backup · iOS/{0}", app.name) : app.name)
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "folder")
                            }
                        }
                        // A phone that is gone should be able to take its
                        // backups with it. Revoking its access deliberately
                        // does not, because the copies belong to the person
                        // rather than to the phone that sent them -- so this is
                        // where they go, on the same trash-then-purge terms as
                        // any other delete.
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { deleting = archive } label: {
                                Label(L("Delete"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog(enablingSource == .photos ? L("Enable photo sync?") : L("Enable folder sync?"),
                            isPresented: Binding(get: { enablingSource != nil }, set: { if !$0 { enablingSource = nil } }),
                            titleVisibility: .visible, presenting: enablingSource) { source in
            Button(L("Agree and enable")) {
                enablingSource = nil
                guard enableScope == sync.scopeID else { return }
                switch source {
                case .photos:
                    requestingPhotos = true
                    Task {
                        await sync.setPhotos(true)
                        requestingPhotos = false
                    }
                case .files:
                    sync.setFiles(true)
                    choosingFolders = sync.folders.isEmpty
                }
            }
            Button(L("Cancel"), role: .cancel) { enablingSource = nil }
        } message: { source in
            Text(source == .photos
                 ? L("Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node {0} in {1}. Sync never deletes originals. You can turn this off anytime.", model.identity?.nodeID ?? "", sync.photosDestination)
                 : L("Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node {0} in {1}. Sync never deletes originals. You can remove folders or turn this off anytime.", model.identity?.nodeID ?? "", sync.filesDestination))
        }
        .fileImporter(isPresented: $choosingFolders, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard enableScope == sync.scopeID else { return }
            switch result {
            case .success(let urls):
                let expectedScope = enableScope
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
        .confirmationDialog(L("Delete this backup folder?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(L("Move to Backup Trash"), role: .destructive) {
                if let archive = deleting, let folder = model.backupObjects.first(where: { $0.path == archive.path }) {
                    Task { await model.trash(folder) }
                }
                deleting = nil
            }
            Button(L("Cancel"), role: .cancel) { deleting = nil }
        } message: {
            Text(deleting?.deviceRoot == sync.destination
                 ? L("Everything this phone has backed up here goes to Backup Trash, and Auto sync starts the folder again on its next pass. Emptying that trash is what frees the space on your node.")
                 : L("Everything in it goes to Backup Trash. Emptying that trash is what frees the space on your node."))
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(sync.isRunning ? L("Stop sync") : L("Sync now")) {
                    if sync.isRunning { sync.stopSync() }
                    else { sync.syncNow() }
                }
                .disabled(!sync.isRunning && !sync.photosEnabled && !sync.filesEnabled)
            }
        }
        .refreshable { await model.refreshBackups() }
        .task {
            model.loadDevices(automatically: true)
            await model.refreshBackups(automatically: true)
        }
    }

    /// A folder is named by the device that reported it as its sync folder;
    /// one no device has claimed keeps its folder name.
    private func deviceName(_ root: String) -> String {
        if root == sync.destination, let name = model.identity?.label, !name.isEmpty { return name }
        if let row = model.devices.first(where: { $0["sync_root"]?.stringValue == root }),
           let name = row["label"]?.stringValue, !name.isEmpty {
            return name
        }
        return (root as NSString).lastPathComponent
    }
}
