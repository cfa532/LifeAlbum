import SwiftUI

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
                            Text(app.archives.isEmpty ? "No backups listed" : "\(app.archives.count) backup folder\(app.archives.count == 1 ? "" : "s")")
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
                    ContentUnavailableView {
                        Label("Not connected", systemImage: "externaldrive.badge.xmark")
                    } description: {
                        Text("Connect to your node to browse your synced files.")
                    }
                } else {
                    appList
                }
            }
            .navigationTitle("Synced")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await model.refresh() }
            .task { await model.refresh(automatically: true) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { TrashView(backups: true) } label: {
                        Label("Backup Trash", systemImage: "trash")
                    }
                }
                if let identity = model.identity {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            AutoSyncView(sync: sync, nodeID: identity.nodeID)
                        } label: {
                            Label("Auto sync settings", systemImage: "gearshape")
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

    private var app: SyncAppEntry {
        SyncArchives.apps(in: model.backupObjects, currentDeviceRoot: sync.destination)
            .first { $0.directory == directory } ?? SyncAppEntry(directory: directory, archives: [])
    }

    var body: some View {
        List {
            if let source = app.source {
                Section {
                    BackupDateLabel(source: source, state: sync.sourceState(source))
                    LabeledContent("Status", value: sync.sourceState(source).message)
                    Button("Commit now") { Task { await model.commitBackupsNow() } }
                } header: {
                    // Where the backup is looked at, rather than in its settings.
                    // While a pass runs, the shared status carries whichever
                    // source reported last ("iOS Files: …" on the Photos page),
                    // so it shows only once both are done; the Status row below
                    // is this source's own progress.
                    HStack(spacing: 8) {
                        if sync.isRunning {
                            Text("Syncing…")
                            ProgressView()
                        } else {
                            Text(sync.status)
                        }
                    }
                    .textCase(nil)
                } footer: {
                    Text("Your node commits new backups overnight. Your other nodes receive them after that, or right away when you commit now.")
                }
            }
            if app.archives.isEmpty {
                ContentUnavailableView {
                    Label("No \(app.name) backups listed", systemImage: app.systemImage)
                } description: {
                    Text("Pull to refresh copies saved on your node. To start copying from this phone, open Auto sync in Settings.")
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
                                    Text(archive.deviceRoot == sync.destination ? "This device" :
                                            archive.isLegacy ? "Earlier backup · iOS/\(app.name)" : app.name)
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
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Delete this backup folder?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Move to Backup Trash", role: .destructive) {
                if let archive = deleting, let folder = model.backupObjects.first(where: { $0.path == archive.path }) {
                    Task { await model.trash(folder) }
                }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text(deleting?.deviceRoot == sync.destination
                 ? "Everything this phone has backed up here goes to Backup Trash, and Auto sync starts the folder again on its next pass. Emptying that trash is what frees the space on your node."
                 : "Everything in it goes to Backup Trash. Emptying that trash is what frees the space on your node.")
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Sync now") { sync.syncNow() }
                    .disabled(!sync.photosEnabled && !sync.filesEnabled)
            }
        }
        .refreshable { await model.refresh() }
        .task {
            model.loadDevices()
            await model.refresh(automatically: true)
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
