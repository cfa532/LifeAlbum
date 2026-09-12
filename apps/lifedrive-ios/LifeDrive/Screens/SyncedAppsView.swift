import SwiftUI

struct SyncedAppsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var sync: AutoSync

    private var apps: [SyncAppEntry] {
        SyncArchives.apps(in: model.backupObjects, currentDeviceRoot: sync.destination)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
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
                        .disabled(model.identity == nil)
                    }
                } footer: {
                    Text(model.identity == nil
                         ? "Connect to your node in Settings to browse your synced files."
                         : "Browse copies saved to your private drive by your devices. Backups remain available when sync is off.")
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

    private var app: SyncAppEntry {
        SyncArchives.apps(in: model.backupObjects, currentDeviceRoot: sync.destination)
            .first { $0.directory == directory } ?? SyncAppEntry(directory: directory, archives: [])
    }

    var body: some View {
        List {
            if let source = app.source {
                Section("This device") {
                    BackupDateLabel(source: source, state: sync.sourceState(source))
                    Text(sync.sourceState(source).message).font(.footnote).foregroundStyle(.secondary)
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
                                    Text(archive.deviceRoot == sync.destination ? "This device" : (archive.deviceRoot as NSString).lastPathComponent)
                                    Text(archive.isLegacy ? "Earlier backup · iOS/\(app.name)" : app.name)
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "folder")
                            }
                        }
                    }
                } footer: {
                    Text("Each device keeps its own backup folder. Open a folder to browse, search or download its files.")
                }
            }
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
        .task { await model.refresh(automatically: true) }
    }
}
