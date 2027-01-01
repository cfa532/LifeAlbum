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
            if model.weChatShown { WeChatBackupSection() }
            if model.lineShown { LineBackupSection() }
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
            .navigationTitle(L("Synced devices"))
            .navigationBarTitleDisplayMode(.inline)
            .nodeOfflineBar()
            .refreshableWhileVisible { await model.refreshBackups() }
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
        .id(sync.scopeID.uuidString + (model.weChatShown ? ".wechat" : "") + (model.lineShown ? ".line" : ""))
    }
}

private struct WeChatBackupSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var enabled: Bool?
    @State private var enabledScope = ""
    @State private var saving = false
    @State private var controlRevision = 0
    @State private var summary:ChatBackupSummary?
    @State private var summaryScope = ""
    @State private var failure: String?

    private var cacheScope: String { (model.identity?.cacheIdentity ?? "unpaired") + ".g\(model.contentGeneration)" }
    private var confirmedEnabled: Bool? {
        (enabledScope == cacheScope ? enabled : nil) ?? ChatBackupCache.enabled(scope: cacheScope, app: "WeChat")
    }
    private var confirmedSummary:ChatBackupSummary? {
        (summaryScope == cacheScope ? summary : nil) ?? ChatBackupCache.summary(scope:cacheScope,app:"WeChat")
    }

    @State private var revisionStamp: String?
    @State private var revisionValue = ""
    private var revision: String {
        let objects = model.backupObjects
        let stamp = objects.isEmpty ? "empty" : "\(model.contentGeneration):\(objects.count):\(objects.first!.id):\(objects.last!.id)"
        if revisionStamp == stamp { return revisionValue }
        revisionStamp = stamp
        revisionValue = objects.filter { $0.parentPath == "/WeChat" }
            .map { $0.path + ":" + $0.contentID }.sorted().joined(separator: "|")
        return revisionValue
    }

    var body: some View {
        Section {
            // Each unlocked account is named by its own name and avatar; the
            // generic WeChat row remains until one is known.
            let accounts = confirmedSummary?.accounts ?? []
            if accounts.isEmpty {
                NavigationLink { ChatListView(app: .wechat) } label: {
                    Label(L("WeChat"), systemImage: "bubble.left.and.bubble.right")
                }
            }
            ForEach(accounts, id: \.path) { account in
                NavigationLink { ChatListView(app: .wechat) } label: {
                    Label { Text(account.title) } icon: { WeChatAccountAvatar(data: account.avatar) }
                }
            }
            if let confirmedEnabled {
                Toggle(isOn: Binding(get: { confirmedEnabled }, set: save)) {
                    HStack(spacing: 8) {
                        Text(L("Back up WeChat"))
                        if saving { ProgressView().controlSize(.small) }
                    }
                }
                // A confirmed cached setting is usable immediately. A background
                // read must not fade the switch on every visit to Synced.
                .disabled(saving || model.identity?.household == nil)
            } else {
                HStack {
                    Text(L("Back up WeChat")); Spacer()
                    if failure == nil { ProgressView().controlSize(.small) }
                }
            }
            if let confirmedSummary {
                if let lastBackup=confirmedSummary.lastBackup {
                    LabeledContent(L("Last backup")) { Text(lastBackup, format: .dateTime) }
                    if !confirmedSummary.computer.isEmpty { LabeledContent(L("Computer"), value: confirmedSummary.computer) }
                } else {
                    Text(L("No WeChat backup yet.")).foregroundStyle(.secondary)
                }
            } else {
                Text(L("Loading…")).foregroundStyle(.secondary)
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
        } header: { Text(L("Chat backup")) } footer: {
            Text(L("Your configured computer backs up WeChat hourly while this switch is on. Keep the computer connected to your node. Chats are encrypted with your chat backup password."))
        }
        .task(id: cacheScope + ":" + revision) { await load() }
    }

    private func load() async {
        guard let identity = model.identity, identity.household != nil, !saving else { return }
        let client = DriveClient(identity: identity, backups: true)
        let scope = cacheScope
        let requestedControlRevision = controlRevision
        do {
            let value: Bool
            if let data = try await client.chatBackupJSON(app: "WeChat", name: "control") {
                let control = try JSONDecoder().decode(Control.self, from: data)
                guard control.version == 1 else { throw HouseholdError(L("This chat backup uses a format this app does not support. Update LePan.")) }
                value = control.backup
            } else { value = false }
            try Task.checkCancellation()
            guard scope == cacheScope, !saving,requestedControlRevision == controlRevision else { return }
            enabled = value
            enabledScope = scope
            ChatBackupCache.save(value, scope: scope, app: "WeChat")
            var latest:ChatBackupSummary
            if let data = try await client.chatBackupJSON(app: "WeChat", name: "status") {
                let status = try JSONDecoder().decode(Status.self, from: data)
                guard status.version == 1 else { throw HouseholdError(L("This chat backup uses a format this app does not support. Update LePan.")) }
                latest=ChatBackupSummary(lastBackup:ISO8601DateFormatter().date(from: status.last_backup),computer:status.computer ?? "")
            } else { latest=ChatBackupSummary(lastBackup:nil,computer:"") }
            latest.accounts=try await accountLabels()
            try Task.checkCancellation()
            guard scope == cacheScope,!saving,requestedControlRevision == controlRevision else{return}
            summary=latest;summaryScope=scope
            ChatBackupCache.save(latest,scope:scope,app:"WeChat")
            failure = nil
        } catch is CancellationError { }
        catch { if scope == cacheScope,!saving,requestedControlRevision == controlRevision {failure = error.localizedDescription} }
    }

    /// Unlocked archives only: a locked one has no readable index, and the
    /// account names are not kept anywhere in plaintext.
    private func accountLabels() async throws -> [ChatAccountLabel] {
        guard let identity = model.identity else { return [] }
        // Ask the node, as the chat list does: the cached backup listing does
        // not include the chat archives.
        let objects = try await DriveClient(identity: identity, backups: true).chatArchiveObjects(app: "WeChat")
        var labels:[ChatAccountLabel]=[]
        for archive in ChatArchives.archives(for: .wechat, in: objects) {
            guard let client=model.client(for:archive.index) else{continue}
            let file=try ChatCrypto.keyFile(try await ChatArchives.read(archive.keyFile,with:client))
            guard let key=await Task.detached(priority:.userInitiated,operation:{ChatKeyStore.load(salt:file.salt)}).value else{continue}
            let data=try await ChatArchives.open(archive.index,name:"index.json",key:key,with:client)
            if let label=try await Task.detached(priority:.userInitiated){try ChatArchives.accountLabel(from:data,archive:archive)}.value { labels.append(label) }
        }
        return labels
    }

    private func save(_ value: Bool) {
        guard let identity = model.identity, !saving else { return }
        controlRevision += 1
        saving = true
        let scope = cacheScope
        Task {
            defer { saving = false }
            do {
                try await DriveClient(identity: identity, backups: true).setChatBackup(value, app: "WeChat")
                guard scope == cacheScope else { return }
                enabled = value
                enabledScope = scope
                ChatBackupCache.save(value, scope: scope, app: "WeChat")
                failure = nil
                if value { await model.placeChatGuide("WeChat") }
            } catch { failure = error.localizedDescription }
        }
    }

    private struct Control: Decodable { let version: Int; let backup: Bool }
    private struct Status: Decodable { let version: Int; let last_backup: String; let computer: String? }
}

/// LINE's capture switch and chat archive in Synced, mirroring WeChat but
/// simpler: the LINE chat archive has no unlockable account list. The computer
/// backs up LINE's chats while this switch is on (Tier-2 chat backup; the old
/// Tier-1 media bucket is retired), and the chat view opens once a backup exists.
private struct LineBackupSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var enabled: Bool?
    @State private var enabledScope = ""
    @State private var saving = false
    @State private var controlRevision = 0
    @State private var summary: ChatBackupSummary?
    @State private var summaryScope = ""
    @State private var failure: String?

    private var cacheScope: String { (model.identity?.cacheIdentity ?? "unpaired") + ".g\(model.contentGeneration)" }
    private var confirmedEnabled: Bool? {
        (enabledScope == cacheScope ? enabled : nil) ?? ChatBackupCache.enabled(scope: cacheScope, app: "LINE")
    }
    private var confirmedSummary: ChatBackupSummary? {
        (summaryScope == cacheScope ? summary : nil) ?? ChatBackupCache.summary(scope: cacheScope, app: "LINE")
    }

    @State private var revisionStamp: String?
    @State private var revisionValue = ""
    private var revision: String {
        let objects = model.backupObjects
        let stamp = objects.isEmpty ? "empty" : "\(model.contentGeneration):\(objects.count):\(objects.first!.id):\(objects.last!.id)"
        if revisionStamp == stamp { return revisionValue }
        revisionStamp = stamp
        revisionValue = objects.filter { $0.parentPath == "/LINE" }
            .map { $0.path + ":" + $0.contentID }.sorted().joined(separator: "|")
        return revisionValue
    }

    var body: some View {
        Section {
            if model.hasLineArchive {
                NavigationLink { ChatListView(app: .line) } label: {
                    Label(L("LINE"), systemImage: "bubble.left.and.bubble.right")
                }
            }
            if let confirmedEnabled {
                Toggle(isOn: Binding(get: { confirmedEnabled }, set: save)) {
                    HStack(spacing: 8) {
                        Text(L("Back up LINE"))
                        if saving { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(saving || model.identity?.household == nil)
            } else {
                HStack {
                    Text(L("Back up LINE")); Spacer()
                    if failure == nil { ProgressView().controlSize(.small) }
                }
            }
            if let confirmedSummary {
                if let lastBackup = confirmedSummary.lastBackup {
                    LabeledContent(L("Last backup")) { Text(lastBackup, format: .dateTime) }
                    if !confirmedSummary.computer.isEmpty { LabeledContent(L("Computer"), value: confirmedSummary.computer) }
                } else {
                    Text(L("No LINE backup yet.")).foregroundStyle(.secondary)
                }
            } else {
                Text(L("Loading…")).foregroundStyle(.secondary)
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
        } header: { Text(L("LINE backup")) } footer: {
            Text(L("Your Mac backs up your LINE chats while this switch is on. Keep the Mac connected to your node. Chats are encrypted with your chat backup password."))
        }
        .task(id: cacheScope + ":" + revision) { await load() }
    }

    private func load() async {
        guard let identity = model.identity, identity.household != nil, !saving else { return }
        let client = DriveClient(identity: identity, backups: true)
        let scope = cacheScope
        let requestedControlRevision = controlRevision
        do {
            let value: Bool
            if let data = try await client.chatBackupJSON(app: "LINE", name: "control") {
                let control = try JSONDecoder().decode(Control.self, from: data)
                guard control.version == 1 else { throw HouseholdError(L("This backup uses a format this app does not support. Update LePan.")) }
                value = control.backup
            } else { value = false }
            try Task.checkCancellation()
            guard scope == cacheScope, !saving, requestedControlRevision == controlRevision else { return }
            enabled = value
            enabledScope = scope
            ChatBackupCache.save(value, scope: scope, app: "LINE")
            let latest: ChatBackupSummary
            if let data = try await client.chatBackupJSON(app: "LINE", name: "status") {
                let status = try JSONDecoder().decode(Status.self, from: data)
                guard status.version == 1 else { throw HouseholdError(L("This backup uses a format this app does not support. Update LePan.")) }
                latest = ChatBackupSummary(lastBackup: ISO8601DateFormatter().date(from: status.last_backup), computer: status.computer ?? "")
            } else { latest = ChatBackupSummary(lastBackup: nil, computer: "") }
            try Task.checkCancellation()
            guard scope == cacheScope, !saving, requestedControlRevision == controlRevision else { return }
            summary = latest
            summaryScope = scope
            ChatBackupCache.save(latest, scope: scope, app: "LINE")
            failure = nil
        } catch is CancellationError { }
        catch { if scope == cacheScope, !saving, requestedControlRevision == controlRevision { failure = error.localizedDescription } }
    }

    private func save(_ value: Bool) {
        guard let identity = model.identity, !saving else { return }
        controlRevision += 1
        saving = true
        let scope = cacheScope
        Task {
            defer { saving = false }
            do {
                try await DriveClient(identity: identity, backups: true).setChatBackup(value, app: "LINE")
                guard scope == cacheScope else { return }
                enabled = value
                enabledScope = scope
                ChatBackupCache.save(value, scope: scope, app: "LINE")
                failure = nil
                if value { await model.placeChatGuide("LINE") }
            } catch { failure = error.localizedDescription }
        }
    }

    private struct Control: Decodable { let version: Int; let backup: Bool }
    private struct Status: Decodable { let version: Int; let last_backup: String; let computer: String? }
}

/// A WeChat account's own avatar in place of the generic chat icon.
private struct WeChatAccountAvatar: View {
    let data: Data?
    var body: some View {
        if let image = data.flatMap(ChatAvatarImages.image) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            Image(systemName: "bubble.left.and.bubble.right")
        }
    }
}

private struct SyncAppBackupsView: View {
    let directory: String
    @ObservedObject var sync: AutoSync
    @EnvironmentObject private var model: AppModel
    @State private var deleting: SyncAppArchive?
    @State private var sharing: DriveObject?
    @State private var detailing: FileDetails?
    @State private var openingArchive: SyncAppArchive?
    @State private var enablingSource: SyncSource?
    @State private var enableScope: UUID?
    @State private var choosingFolders = false
    @State private var syncAfterFolderSelection = false
    @State private var requestingPhotos = false
    @State private var showingCurrentErrors = false

    private var app: SyncAppEntry {
        SyncArchives.apps(in: model.backupObjects, currentDeviceRoot: sync.destination)
            .first { $0.directory == directory } ?? SyncAppEntry(directory: directory, archives: [])
    }

    var body: some View {
        List {
            if let source = app.source {
                Section {
                    Toggle(L("Auto sync"), isOn: Binding(
                        get: { isEnabled(source) },
                        set: { enabled in
                            if enabled {
                                enableScope = sync.scopeID
                                enablingSource = source
                            } else if source == .photos {
                                Task { await sync.setPhotos(false) }
                            } else {
                                sync.setFiles(false)
                            }
                        }))
                        .disabled(requestingPhotos)
                }
                if source == .files {
                    Section {
                        ForEach(sync.folders) { folder in
                            Label(folder.name, systemImage: "folder")
                        }
                        Button(L("Choose folders…")) { chooseFilesFolder() }
                    }
                }
                Section {
                    BackupDateLabel(source: source, state: sync.sourceState(source))
                    LabeledContent(L("Status")) {
                        Text(withoutEndingPeriod(sync.sourceState(source).message))
                    }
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
                        .allowsHitTesting(false)
                        .overlay {
                            FileItemPressSurface(itemID: archive.id, name: deviceName(archive.deviceRoot), isFolder: true,
                                actions: archiveActions(archive)) { openingArchive = archive }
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
        .navigationDestination(isPresented: Binding(get: { openingArchive != nil }, set: { if !$0 { openingArchive = nil } })) {
            if let archive = openingArchive {
                FilesView(parentPath: archive.path, title: app.name, area: .backup(archive.path))
            }
        }
        .sheet(item: $detailing) { FileDetailsSheet(details: $0) }
        .sheet(item: $sharing) { object in
            NavigationStack { ShareComposerView(object: object) }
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
                 ? L("Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node {0} in {1}. Sync never deletes originals. You can turn this off anytime.", model.nodeLabel ?? "", sync.photosDestination)
                 : L("Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node {0} in {1}. Sync never deletes originals. You can remove folders or turn this off anytime.", model.nodeLabel ?? "", sync.filesDestination))
        }
        .fileImporter(isPresented: $choosingFolders, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard enableScope == sync.scopeID else { return }
            switch result {
            case .success(let urls):
                let expectedScope = enableScope
                Task {
                    guard expectedScope == sync.scopeID else { return }
                    await sync.addFolders(urls)
                    guard expectedScope == sync.scopeID else { return }
                    if syncAfterFolderSelection && sync.filesEnabled && !sync.folders.isEmpty {
                        sync.syncNow()
                    }
                    syncAfterFolderSelection = false
                }
            case .failure(let error):
                syncAfterFolderSelection = false
                sync.error = error.localizedDescription
            }
        }
        .alert(L("Auto sync"), isPresented: Binding(get: { showingCurrentErrors && sync.error != nil }, set: { if !$0 { sync.error = nil } })) {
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
                Button(sync.isRunning && sourceEnabled && !needsFilesFolder ? L("Stop sync") : L("Sync now")) {
                    if needsFilesFolder {
                        syncAfterFolderSelection = true
                        chooseFilesFolder()
                    }
                    else if sync.isRunning { sync.stopSync() }
                    else { sync.syncNow() }
                }
                .disabled(!sourceEnabled)
            }
        }
        .onAppear {
            sync.error = nil
            showingCurrentErrors = true
        }
        .onDisappear { showingCurrentErrors = false }
        .refreshableWhileVisible { await model.refreshBackups() }
        .task {
            model.loadDevices(automatically: true)
            await model.refreshBackups(automatically: true)
        }
    }

    private var needsFilesFolder: Bool {
        app.source == .files && sync.folders.isEmpty
    }

    private func archiveActions(_ archive: SyncAppArchive) -> [FileItemMenuAction] {
        var actions: [FileItemMenuAction] = []
        if let object = model.backupObjects.first(where: { $0.path == archive.path }) {
            actions.append(FileItemMenuAction(id: "share", title: L("Share"), icon: "link") { sharing = object })
            actions.append(FileItemMenuAction(id: "details", title: L("Details"), icon: "info.circle") { detailing = FileDetails(object) })
        }
        actions.append(FileItemMenuAction(id: "trash", title: L("Move to Trash"), icon: "trash", destructive: true) { deleting = archive })
        return actions
    }

    private func chooseFilesFolder() {
        enableScope = sync.scopeID
        if sync.filesEnabled { choosingFolders = true }
        else { enablingSource = .files }
    }

    private func isEnabled(_ source: SyncSource) -> Bool {
        source == .photos ? sync.photosEnabled : sync.filesEnabled
    }

    private var sourceEnabled: Bool {
        if let source = app.source { return isEnabled(source) }
        return sync.photosEnabled || sync.filesEnabled
    }

    private func withoutEndingPeriod(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(".") || trimmed.hasSuffix("。") else { return trimmed }
        return String(trimmed.dropLast())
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
