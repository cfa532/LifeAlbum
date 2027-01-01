import AVKit
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Browsing, reading and writing the drive.
///
/// Laid out to match the web client rather than to a phone convention, because
/// the web client's arrangement is the considered one: an Add menu that gathers
/// the three ways to put something in a folder, a tools row for how the folder
/// is shown, and a per-item menu holding everything you can do to one thing.
/// This screen had none of that and scattered the same actions across a tab bar.
///
/// One view serves every folder -- a subfolder pushes another copy -- so there
/// is no second listing to keep in step, and the navigation title is the
/// current folder exactly as the web page's heading is.
struct FilesView: View {
    let parentPath: String
    let title: String
    /// The root carries the things that belong to the drive rather than to a
    /// folder: what is waiting, the links, the scanner, the trash.
    var isRoot = false
    var area: DriveArea = .files

    @EnvironmentObject private var model: AppModel
    @AppStorage("lifedrive.files.grid") private var gridView = true
    @AppStorage("lifedrive.files.searchContents") private var includeContents = false

    @Environment(\.scenePhase) private var scenePhase
    // Visibility changes belong to the scheduler, not SwiftUI state: changing
    // parent state for every entering/leaving card re-sorts and lays out the grid.
    @State private var previewPrefetch = NearbyPreviewScheduler()

    private struct PreviewPrefetchRequest: Equatable {
        let identity: String
        let objects: [DriveObject]
        let active: Bool
    }

    @State private var showingAvatar = false
    @State private var creatingFolder = false
    @State private var connectingNetworkDrive = false
    @State private var networkDrives: [NetworkDrive] = []
    @State private var networkRevision = UUID()
    @State private var openingNetworkDrive: NetworkDrive?
    @StateObject private var networkActions = NetworkConnectionActions()
    @State private var folderName = ""
    @State private var importing = false
    @State private var picking: [PhotosPickerItem] = []
    @State private var renaming: DriveObject?
    @State private var newName = ""
    @State private var sharing: DriveObject?
    @State private var shareChoice: DriveObject?
    @State private var sending: DriveObject?
    @State private var detailing: FileDetails?
    @State private var requestingInto: String?
    @State private var relocating: (objects: [DriveObject], copy: Bool)?
    /// Selection starts from the toolbar; holding an item opens its menu.
    @State private var selecting = false
    @State private var openingFolder: DriveObject?
    /// The file whose bytes are being fetched for a preview, so the item it was
    /// tapped on can say so instead of the screen sitting still.
    @State private var openingFile: String?
    @State private var chosen: Set<String> = []
    @State private var previewing: URL?
    @State private var reading: MarkdownDocument?
    @State private var viewing: MediaGallerySession?
    @State private var viewerSelectionID: String?
    @State private var viewerReveal: FileBrowserReveal?
    @State private var viewerAction: (() -> Void)?
    @State private var searchText = ""
    @State private var searchDraft = ""
    @State private var enteringSearch = false
    @State private var searchContents = false
    @State private var contentMatches: Set<DriveObject> = []
    @State private var contentSearchBusy = false
    @State private var contentChecked = 0
    @State private var contentSkipped = 0
    @State private var searchRevision = UUID()

    private struct ContentSearchRequest: Hashable {
        let revision: UUID
        let query: String
        let identity: String
        let files: [DriveObject]
    }

    private var contentSearchRequest: ContentSearchRequest {
        ContentSearchRequest(
            revision: searchRevision,
            query: isSearching && searchContents ? searchQuery : "",
            identity: model.identity?.cacheIdentity ?? "",
            files: isSearching && searchContents ? model.files(in: parentPath, area: area).filter {
                FileContentSearch.supports($0) && !$0.displayName.localizedStandardContains(searchQuery)
            } : [])
    }

    private var searchQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !searchQuery.isEmpty }
    private var homeNetworkDrives: [NetworkDrive] {
        isRoot && area.isFiles && !isSearching && model.identity?.household != nil ? networkDrives : []
    }
    private var networkRequestID: String {
        (model.identity?.cacheIdentity ?? "") + ":" + networkRevision.uuidString
    }
    private var sortPreference: AppModel.SortPreference {
        model.sortPreference(for: parentPath, area: area)
    }
    private var items: [DriveObject] {
        isSearching
            ? model.searchFiles(in: parentPath, matching: searchQuery, area: area,
                                contentMatches: searchContents ? contentMatches : [])
            : model.children(of: parentPath, area: area)
    }

    /// The folder this screen shows, as listed in its parent, so the "…" menu
    /// can share it. The root has no such record.
    private var currentFolder: DriveObject? {
        guard !isRoot, parentPath != "/" else { return nil }
        let parent = (parentPath as NSString).deletingLastPathComponent
        return model.children(of: parent.isEmpty ? "/" : parent, area: area)
            .first { $0.path == parentPath && $0.isFolder }
    }

    var body: some View {
        let ordered = items
        let prefetchRequest = PreviewPrefetchRequest(identity: model.identity?.cacheIdentity ?? "",
                                                     objects: ordered, active: scenePhase == .active)
        return presenting(
            listing(ordered)
                .fileBrowserAppearance()
                .navigationTitle(title)
                // The same compact heading in every folder. A large title at
                // the root is a second layout for the same screen: the header
                // reflows on the way in and again on the way out, moving the
                // first row about fifty points under a toolbar that stays put.
                .navigationBarTitleDisplayMode(.inline)
                .nodeOfflineBar()
                .toolbar { toolbar }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if isSearching { searchSummary }
                }
                .task(id: networkRequestID) { await loadNetworkDrives() }
                .onChange(of: model.identity?.cacheIdentity) { _, _ in
                    networkDrives = []; connectingNetworkDrive = false; openingNetworkDrive = nil
                }
                .onChange(of: searchQuery) { _, _ in endSelection() }
                .onChange(of: ordered.map(\.id)) { _, ids in chosen.formIntersection(ids) }
                .task(id: contentSearchRequest) { await searchFileContents(contentSearchRequest) }
                .onChange(of: prefetchRequest, initial: true) { [weak model] _, request in
                    previewPrefetch.update(objects: request.objects, identity: request.identity,
                                           active: request.active) { [weak model] object in
                        _ = await model?.previewThumbnail(for: object, prefetch: true)
                    }
                }
                .onAppear { previewPrefetch.resume() }
                .onDisappear { previewPrefetch.stop() }
                // Its own bar rather than a bottomBar toolbar: the main tabs
                // already float there, and a toolbar in that placement
                // is laid out around them -- the actions ended up behind the
                // tab pill. A safe-area inset sits above it.
                .safeAreaInset(edge: .bottom) { selectionBar }
        )
    }

    @ViewBuilder
    private func listing(_ items: [DriveObject]) -> some View {
        if isSearching && items.isEmpty {
            if contentSearchBusy {
                ProgressView(L("Searching file contents…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(contentSkipped > 0 ? L("No matches in searched files") : L("No matching files"),
                                       systemImage: "magnifyingglass",
                                       description: Text(L("Try other keywords. Search includes this folder and all subfolders.")))
            }
        } else if model.identity == nil {
            NotConnectedView(message: L("Tap here to connect to your node and see your files."))
        } else if items.isEmpty && homeNetworkDrives.isEmpty {
            ContentUnavailableView(L("Nothing here yet"), systemImage: "tray",
                                   description: Text(area.isFiles ? L("Add files with the button above.") : L("No backed-up files are listed in this folder.")))
        } else {
            browser(items)
        }
    }

    private var searchSummary: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Results for “{0}”", searchQuery))
                    .font(.subheadline).lineLimit(2)
                Text(L("{0} matching file{1} · This folder and subfolders", items.count, items.count == 1 ? "" : "s"))
                    .font(.caption).foregroundStyle(.secondary)
                if contentSearchBusy {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L("Searching contents · {0} of {1} checked", contentChecked, contentSearchRequest.files.count))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if searchContents {
                    Text(L("Names and file contents"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if contentSkipped > 0 {
                    Text(L("{0} file{1} could not be searched: unavailable, unreadable, or over 20 MB.", contentSkipped, contentSkipped == 1 ? "" : "s"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(L("Clear")) { searchText = "" }
                .accessibilityLabel(L("Clear search and show this folder"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func searchLocation(for object: DriveObject) -> String {
        guard object.parentPath != parentPath else { return L("This folder") }
        let prefix = parentPath == "/" ? "/" : parentPath + "/"
        return String(object.parentPath.dropFirst(prefix.count))
    }

    private func searchFileContents(_ request: ContentSearchRequest) async {
        guard !Task.isCancelled else { return }
        contentMatches = []
        contentChecked = 0
        contentSkipped = 0
        contentSearchBusy = !request.files.isEmpty
        guard !request.query.isEmpty else { return }
        // One download at a time keeps searches from flooding the node. The
        // task is cancelled when the query, listing, identity, or view changes.
        for object in request.files {
            guard !Task.isCancelled else { return }
            do {
                let matched = try await model.fileContentMatches(object, query: request.query)
                guard !Task.isCancelled else { return }
                if matched == true { contentMatches.insert(object) }
                if matched == nil { contentSkipped += 1 }
            } catch {
                guard !Task.isCancelled else { return }
                contentSkipped += 1
            }
            contentChecked += 1
        }
        contentSearchBusy = false
    }

    /// Every dialog, importer and cover this screen can raise. Split off the
    /// main chain because the type-checker gives up on one long enough to hold
    /// all of them.
    private func presenting<Base: View>(_ base: Base) -> some View {
        base
            .fullScreenCover(isPresented: $showingAvatar) { AvatarViewer() }
            .modifier(NetworkConnectionDialogs(actions: networkActions, changed: networkConnectionChanged))
            .navigationDestination(item: $openingNetworkDrive) { drive in
                NetworkDrivesView(initialDrive: drive, onConnectionsChanged: networkConnectionChanged)
            }
            .sheet(isPresented: $connectingNetworkDrive) {
                NetworkDriveConnectionSheet { drive in
                    networkDrives.removeAll { $0.id == drive.id }
                    networkDrives.insert(drive, at: 0)
                    networkRevision = UUID()
                }
            }
            .navigationDestination(item: $openingFolder) { folder in
                FilesView(parentPath: folder.path, title: folder.displayName, area: area)
            }
            .fullScreenCover(isPresented: $enteringSearch) {
                FileSearchDialog(keywords: $searchDraft, includeContents: $includeContents,
                                 allowsContentSearch: area.isFiles) {
                    endSelection()
                    contentMatches = []
                    contentSkipped = 0
                    searchContents = area.isFiles && includeContents
                    searchText = searchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    searchRevision = UUID()
                }
            }
            .alert(L("New folder"), isPresented: $creatingFolder) {
                TextField(L("Name"), text: $folderName)
                Button(L("Cancel"), role: .cancel) { folderName = "" }
                Button(L("Create")) {
                    let name = folderName
                    folderName = ""
                    Task { await model.createFolder(named: name, in: parentPath) }
                }
            }
            .alert(L("Rename"), isPresented: renamingActive) {
                TextField(L("Name"), text: $newName)
                Button(L("Cancel"), role: .cancel) { renaming = nil }
                Button(L("Rename")) {
                    if let object = renaming { let name = newName; Task { await model.rename(object, to: name) } }
                    renaming = nil
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                Task { await model.upload(urls, into: parentPath) }
            }
            .onChange(of: picking) { _, chosen in uploadPicked(chosen) }
            .sheet(item: $sharing) { object in
                NavigationStack { ShareComposerView(object: object, destination: nil) }
            }
            .confirmationDialog(L("Share"), item: $shareChoice, titleVisibility: .visible) { object in
                Button(L("Share a link")) { sharing = object }
                Button(L("Send a copy")) { sending = object }
                Button(L("Cancel"), role: .cancel) {}
            } message: { object in
                Text(object.displayName)
            }
            .sheet(item: $sending) { object in
                FileSendSheet(object: object)
            }
            .sheet(item: $detailing) { FileDetailsSheet(details: $0) }
            .sheet(item: requestDestination) { destination in
                NavigationStack { ShareComposerView(object: nil, destination: destination.path) }
            }
            .sheet(item: relocation) { move in
                NavigationStack { FolderPickerView(move: move, area: move.copy ? .files : area) }
            }
            .quickLookPreview($previewing)
            .fullScreenCover(item: $reading) { MarkdownViewer(document: $0) }
            .fullScreenCover(item: $viewing, onDismiss: {
                model.mediaArrived()
                if let id = viewerSelectionID, items.contains(where: { $0.id == id }) {
                    viewerReveal = FileBrowserReveal(id: id)
                }
                viewerSelectionID = nil
                let action = viewerAction
                viewerAction = nil
                action?()
            }) { session in
                MediaGalleryScreen(session: session, selectionID: $viewerSelectionID, chosen: selecting ? $chosen : nil) { item in
                    // As in the list, selecting replaces the actions on a single file.
                    guard !selecting, case .file(let object) = item else { return [] }
                    guard !model.isChangingFile(object.path, area: area) else { return [] }
                    return itemActions(for: object).map { action in
                        FileItemMenuAction(id: action.id, title: action.title, icon: action.icon, destructive: action.destructive) {
                            // Present the existing Files dialog only after the cover closes.
                            viewerAction = action.perform
                            viewing = nil
                        }
                    }
                }
                .presentationBackground(.clear)
            }
    }

    private var renamingActive: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var requestDestination: Binding<Destination?> {
        Binding(get: { requestingInto.map(Destination.init) }, set: { requestingInto = $0?.path })
    }

    private var relocation: Binding<Relocation?> {
        Binding(get: { relocating.map { Relocation(objects: $0.objects, copy: $0.copy) } },
                set: { if $0 == nil { relocating = nil } })
    }

    /// A picked photo arrives as a Transferable, not a file the app can read in
    /// place, so it is copied out first -- keeping the name the library gave it
    /// -- and then uploaded exactly as a chosen file is.
    private func uploadPicked(_ chosen: [PhotosPickerItem]) {
        guard !chosen.isEmpty else { return }
        picking = []
        Task {
            var urls: [URL] = []
            for item in chosen {
                if let media = try? await item.loadTransferable(type: PickedMedia.self) {
                    urls.append(media.url)
                }
            }
            guard !urls.isEmpty else {
                model.message = L("Those items could not be read from your photo library.")
                return
            }
            await model.upload(urls, into: parentPath)
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: - The two menus at the top

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isRoot && area.isFiles {
            if #available(iOS 26.0, *) {
                ToolbarItem(placement: .topBarLeading) { ProfileAvatarView { showingAvatar = true } }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { ProfileAvatarView { showingAvatar = true } }
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            // Two separate buttons rather than one Add menu. Photos and files
            // come from different pickers on a phone, and putting a picture on
            // the drive is the common case -- it should not be two taps behind
            // a menu.
            if area.isFiles {
                PhotosPicker(selection: $picking, matching: .any(of: [.images, .videos])) {
                    Image(systemName: "photo.badge.plus")
                }
                Button { importing = true } label: { Image(systemName: "doc.badge.plus") }
            }

            Menu {
                Button {
                    searchDraft = searchText
                    enteringSearch = true
                } label: {
                    Label(L("Search"), systemImage: "magnifyingglass")
                }
                Divider()
                // A submenu: iOS caps a menu's height, and five sort rows inline pushed the
                // folder actions out of view. Android's menu opens the same submenu.
                Menu {
                    ForEach(AppModel.SortOrder.allCases) { order in
                        Button {
                            model.chooseSort(order, for: parentPath, area: area)
                        } label: {
                            HStack {
                                Text(L(order.title))
                                Spacer()
                                if sortPreference.order == order {
                                    Image(systemName: sortPreference.ascending ? "arrow.up" : "arrow.down")
                                        .accessibilityLabel(sortPreference.ascending ? L("Ascending") : L("Descending"))
                                }
                            }
                        }
                    }
                } label: {
                    Label(L("Sort"), systemImage: "arrow.up.arrow.down")
                }
                Divider()
                Button {
                    gridView.toggle()
                } label: {
                    Label(gridView ? L("List view") : L("Grid view"),
                          systemImage: gridView ? "list.bullet" : "square.grid.2x2")
                }
                Button { selecting = true } label: { Label(L("Select"), systemImage: "checkmark.square") }
                    .disabled(items.isEmpty)
                Divider()
                if area.isFiles {
                    Button { creatingFolder = true } label: { Label(L("New folder"), systemImage: "folder.badge.plus") }
                    if model.identity?.household != nil {
                        Button { connectingNetworkDrive = true } label: {
                            Label(L("Add Shared Drive"), systemImage: "externaldrive.badge.plus")
                        }
                        .disabled(model.identity?.household?.manager != true)
                    }
                }
                if let folder = currentFolder {
                    // Shares the folder this screen shows, as the item menu
                    // shares one inside it.
                    Button { sharing = folder } label: { Label(L("Share"), systemImage: "link") }
                }
                if isRoot {
                    // Rare, drive-wide destinations. Managing links and what
                    // arrived over them lives in Settings -> Sharing.
                    NavigationLink { TrashView() } label: { Label(L("Trash"), systemImage: "trash") }
                    // Legacy installs sign a browser in from here. A household
                    // does it from Settings -> My devices, beside the rest of
                    // its device management, so this menu carries nothing for
                    // them -- not even the divider.
                    if model.identity?.household == nil {
                        Divider()
                        NavigationLink { ScanView() } label: { Label(L("Sign a browser in"), systemImage: "qrcode.viewfinder") }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    // MARK: - The two ways to show a folder

    private struct CellState: Hashable {
        let selecting: Bool
        var selected = false
        var busy = false
        var location: String?
        var canManage = false
        var active = true
    }

    private func browser(_ items: [DriveObject]) -> some View {
        let entries = homeNetworkDrives.map(FileBrowserEntry.connection) + items.map(FileBrowserEntry.file)
        return FileBrowserCollection(entries: entries, grid: gridView, reveal: viewerReveal, refresh: {
            if area.isFiles { await model.refresh() }
            else { await model.refreshBackups() }
            await loadNetworkDrives()
        }, visibility: { entry, visible in
            if case .file(let object) = entry { previewPrefetch.setVisible(object.id, visible) }
        }, swipe: { entry in
            guard case .file(let object) = entry, !selecting, !itemIsBusy(object) else { return nil }
            let action = UIContextualAction(style: .destructive, title: L("Delete")) { _, _, done in
                Task { await model.trash(object) }
                done(true)
            }
            action.image = UIImage(systemName: "trash")
            return UISwipeActionsConfiguration(actions: [action])
        }, rowState: { entry in
            switch entry {
            case .file(let object):
                AnyHashable(CellState(selecting: selecting, selected: chosen.contains(object.id),
                                      busy: itemIsBusy(object), location: isSearching ? searchLocation(for: object) : nil,
                                      active: scenePhase == .active))
            case .connection:
                AnyHashable(CellState(selecting: selecting, busy: networkActions.working,
                                      canManage: model.identity?.household?.manager == true))
            case .network:
                AnyHashable(0)
            }
        }) { entry in
            Group {
                switch entry {
                case .file(let object):
                    if gridView { card(for: object) }
                    else { row(for: object) }
                case .connection(let drive):
                    networkDriveLink(drive, grid: gridView)
                case .network:
                    EmptyView()
                }
            }
            .environmentObject(model)
            .environment(\.scenePhase, scenePhase)
        }
        .id(gridView)
    }

    private func itemIsBusy(_ object: DriveObject) -> Bool {
        model.isChangingFile(object.path, area: area) || openingFile == object.path
    }

    private func loadNetworkDrives() async {
        guard isRoot, area.isFiles, model.identity?.household != nil, let client = model.client else { return }
        guard let identity = model.identity?.cacheIdentity else { return }
        let revision = networkRevision
        let cache = NetworkListingCache.shared
        let generation = await cache.generation
        if networkDrives.isEmpty, let cached = await cache.drives(scope: identity) {
            guard !Task.isCancelled, model.identity?.cacheIdentity == identity, networkRevision == revision else { return }
            networkDrives = orderedNetworkDrives(cached)
        }
        do {
            let result = try await client.householdCall("network.list")
            NetworkReadLimit.learn(result)
            guard await cache.generation == generation, !Task.isCancelled,
                  model.identity?.cacheIdentity == identity, networkRevision == revision,
                  let rows = result["drives"]?.listValue else { return }
            networkDrives = orderedNetworkDrives(rows.map(NetworkDrive.init))
            await cache.saveDrives(networkDrives, scope: identity, generation: generation)
        } catch {
            guard !Task.isCancelled, model.identity?.cacheIdentity == identity, networkRevision == revision else { return }
            if error.localizedDescription.contains("revoked") || error.localizedDescription.contains("not enrolled") {
                await cache.forget(scope: identity)
                guard model.identity?.cacheIdentity == identity, networkRevision == revision else { return }
                networkDrives = []
            }
            // Transport failures retain this account's saved links.
        }
    }

    private func orderedNetworkDrives(_ drives: [NetworkDrive]) -> [NetworkDrive] {
        drives.sorted {
            if $0.addedAt != $1.addedAt { return $0.addedAt > $1.addedAt }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func networkConnectionChanged(_ original: NetworkDrive, _ updated: NetworkDrive?) {
        if let index = networkDrives.firstIndex(where: { $0.id == original.id }) {
            if let updated { networkDrives[index] = updated }
            else { networkDrives.remove(at: index) }
        }
        networkRevision = UUID()
    }

    private func networkDriveLink(_ drive: NetworkDrive, grid: Bool) -> some View {
        let canManage = model.identity?.household?.manager == true
        let actions: [FileItemMenuAction] = canManage ? [
            FileItemMenuAction(id: "rename", title: L("Rename"), icon: "pencil") { networkActions.rename(drive) },
            FileItemMenuAction(id: "delete-connection", title: L("Delete Connection"), icon: "trash", destructive: true) { networkActions.remove(drive) }
        ] : []
        return NetworkDriveItemLabel(drive: drive, grid: grid)
            .frame(maxWidth: .infinity).contentShape(Rectangle())
            .allowsHitTesting(false).accessibilityHidden(true)
            .overlay {
                FileItemPressSurface(itemID: "network-drive-" + drive.id, name: drive.name, isFolder: true, actions: actions) {
                    guard !selecting, !networkActions.working else { return }
                    openingNetworkDrive = drive
                }
            }
            .disabled(selecting || networkActions.working)
            .id("network-drive-" + drive.id)
    }

    @ViewBuilder
    private func card(for object: DriveObject) -> some View {
        // The box is a sibling of the card's button, not something inside its
        // label: a control nested in another control's label never receives the
        // tap itself.
        ZStack(alignment: .topTrailing) {
            cardControl(for: object)
            if selecting && !model.isChangingFile(object.path, area: area) { box(for: object) }
        }
    }

    private func cardControl(for object: DriveObject) -> some View {
        let busy = itemIsBusy(object)
        // Keep the label's identity, including its loaded thumbnail, while opening.
        return itemControl(for: object, grid: true)
            .allowsHitTesting(!busy)
            .overlay(alignment: .bottomTrailing) {
                if busy { ProgressView().controlSize(.small) }
            }
    }

    @ViewBuilder
    private func row(for object: DriveObject) -> some View {
        HStack(spacing: 12) {
            rowControl(for: object)
            if selecting && !model.isChangingFile(object.path, area: area) { box(for: object) }
        }
    }

    private func rowControl(for object: DriveObject) -> some View {
        let busy = itemIsBusy(object)
        return itemControl(for: object, grid: false)
            .allowsHitTesting(!busy)
            .overlay(alignment: .trailing) {
                if busy { ProgressView().controlSize(.small) }
            }
    }

    /// The label can refresh its thumbnail without replacing the native
    /// control that owns the current touch and long-press menu interaction.
    private func itemControl(for object: DriveObject, grid: Bool) -> some View {
        FileItemLabel(object: object, grid: grid, location: isSearching ? searchLocation(for: object) : nil)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay {
            FileItemPressSurface(itemID: object.id, name: object.displayName,
                                 isFolder: object.isFolder, actions: selecting ? [] : itemActions(for: object)) {
                guard !model.isChangingFile(object.path, area: area) else { return }
                // While selecting, a file still opens; its tick box, here or in the
                // viewer, selects it. A folder is ticked, since opening it would
                // leave the selection behind.
                if !object.isFolder { open(object) }
                else if selecting { chosen.formSymmetricDifference([object.id]) }
                else { openingFolder = object }
            }
        }
    }

    /// Both layouts use this one action list, including the managed Share flow.
    private func itemActions(for object: DriveObject) -> [FileItemMenuAction] {
        var actions: [FileItemMenuAction] = []
        // One Share covers both a link to the item and sending the file itself.
        actions.append(FileItemMenuAction(id: "share", title: L("Share"), icon: "square.and.arrow.up") {
            if object.isFolder { sharing = object } else { shareChoice = object }
        })
        if area.isFiles && object.isFolder {
            actions.append(FileItemMenuAction(id: "request", title: L("Request files"), icon: "tray.and.arrow.down") {
                requestingInto = object.path
            })
        }
        if !object.isFolder {
            actions.append(FileItemMenuAction(id: "download", title: L("Download"), icon: "arrow.down.to.line") {
                NetworkDownloadManager.shared.add(object, model: model)
            })
        }
        actions.append(FileItemMenuAction(id: "rename", title: L("Rename"), icon: "pencil") {
            renaming = object; newName = object.displayName
        })
        actions.append(FileItemMenuAction(id: "move", title: L("Move"), icon: "folder") {
            relocating = ([object], false)
        })
        actions.append(FileItemMenuAction(id: "copy", title: L("Copy to"), icon: "doc.on.doc") {
            relocating = ([object], true)
        })
        // Where Android has it: the node saves an MP4 beside the original.
        if area.isFiles && AppModel.convertsToMp4(object) {
            actions.append(FileItemMenuAction(id: "convert", title: L("Convert to MP4"), icon: "play.rectangle") {
                model.startConversion(object)
            })
        }
        actions.append(FileItemMenuAction(id: "details", title: L("Details"), icon: "info.circle") {
            detailing = FileDetails(object)
        })
        actions.append(FileItemMenuAction(id: "trash", title: L("Move to Trash"), icon: "trash", destructive: true) {
            Task { await model.trash(object) }
        })
        return actions
    }

    // MARK: - Choosing several

    /// Drawn rather than taken from a symbol, so the border is the same border
    /// whether the box is ticked or not.
    ///
    /// A "square" symbol carries its outline in its own colour, which is fine
    /// against a list row and gone against a photograph: in the grid the box
    /// sits on the cover itself. A stroked shape over a filled one keeps the
    /// edge under the tick as well, where the symbol pair had none.
    private func box(for object: DriveObject) -> some View {
        SelectionBox(chosen: $chosen, id: object.id)
    }

    /// What the bar acts on, in the order the folder shows them rather than the
    /// order they were tapped.
    private var selected: [DriveObject] { items.filter { chosen.contains($0.id) } }

    @ViewBuilder
    private var selectionBar: some View {
        if selecting {
            // Tighter than the trash bar: six controls must still fit a 375-point phone.
            HStack(spacing: 16) {
                Text(chosen.isEmpty ? L("Select items") : L("{0} selected", chosen.count))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                // Where Android has it. It ticks every item that shows a tick box; one
                // still being moved or uploaded cannot be ticked by hand either.
                let selectable = items.filter { !model.isChangingFile($0.path, area: area) }.map(\.id)
                let all = !selectable.isEmpty && chosen.isSuperset(of: selectable)
                SelectAllButton(all: all) { chosen = all ? [] : Set(selectable) }
                Group {
                    // A link covers one file or folder, so Share needs exactly one.
                    Button {
                        let object = selected.first
                        endSelection()
                        guard let object else { return }
                        if object.isFolder { sharing = object } else { shareChoice = object }
                    } label: { Image(systemName: "square.and.arrow.up") }
                        .disabled(chosen.count != 1)
                        .accessibilityLabel(L("Share"))
                    Button { relocating = (selected, false) } label: { Image(systemName: "folder") }
                    Button { relocating = (selected, true) } label: { Image(systemName: "doc.on.doc") }
                    Button(role: .destructive) {
                        let doomed = selected
                        endSelection()
                        Task { await model.trash(doomed) }
                    } label: {
                        Image(systemName: "trash")
                    }
                }
                .disabled(chosen.isEmpty)
                Button(L("Done")) { endSelection() }
                    .font(.body.weight(.medium))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }

    private func endSelection() {
        selecting = false
        chosen = []
    }

    private func open(_ object: DriveObject) {
        if object.previewKind == "video" || object.previewKind == "image" {
            // Snapshot the current folder/search order so refreshes cannot move the viewer.
            viewerSelectionID = object.id
            viewing = MediaGallerySession(initial: object, items: items.filter { !$0.isFolder && ($0.previewKind == "image" || $0.previewKind == "video") })
            return
        }
        Task {
            openingFile = object.path
            defer { if openingFile == object.path { openingFile = nil } }
            let local = await model.localCopy(of: object)
            // Markdown is read in the app, formatted; anything else, or a file too large
            // to format comfortably, goes to the system preview.
            if object.isMarkdown, object.size <= 1_048_576, let local,
               let text = try? String(contentsOf: local, encoding: .utf8) {
                reading = MarkdownDocument(name: object.displayName, text: text)
            } else {
                previewing = local
            }
        }
    }
}

/// Select all in a selection bar, as Android draws it: an outline that the bar's other
/// actions' tint does not reach, filled and tinted only while everything is selected,
/// when tapping it deselects.
private struct SelectAllButton: View {
    let all: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: all ? "square.dashed.inset.filled" : "square.dashed")
                .foregroundStyle(all ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .accessibilityLabel(all ? L("Deselect all") : L("Select all"))
    }
}

/// The tick box a folder, both trash areas and the full-screen viewer show for an item
/// while selecting. Its touch area is larger than the box: a near miss opens the file.
private struct SelectionBox: View {
    @Binding var chosen: Set<String>
    let id: String

    var body: some View {
        let ticked = chosen.contains(id)
        Button {
            if ticked { chosen.remove(id) } else { chosen.insert(id) }
        } label: {
            RoundedRectangle(cornerRadius: 5)
                .fill(ticked ? Color.accentColor : Color(.systemBackground).opacity(0.9))
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(ticked ? Color.accentColor : Color.secondary, lineWidth: 1.5)
                }
                .overlay {
                    if ticked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 22, height: 22)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ticked ? L("Deselect") : L("Select"))
    }
}

/// UIKit owns tap-versus-hold arbitration on the complete item rectangle.
/// There is no competing SwiftUI Button/NavigationLink or tap recognizer.
struct FileItemMenuAction {
    let id: String
    let title: String
    let icon: String
    var destructive = false
    let perform: () -> Void

}

struct FileItemPressSurface: UIViewRepresentable {
    let itemID: String
    let name: String
    let isFolder: Bool
    let actions: [FileItemMenuAction]
    let open: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> FileItemPressButton {
        let button = FileItemPressButton(type: .custom)
        button.backgroundColor = .clear
        button.addTarget(context.coordinator, action: #selector(Coordinator.activate), for: .primaryActionTriggered)
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold))
        hold.minimumPressDuration = 0.45
        hold.cancelsTouchesInView = true
        button.addGestureRecognizer(hold)
        return button
    }

    func updateUIView(_ button: FileItemPressButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.open = open
        coordinator.actions = actions
        coordinator.name = name
        button.accessibilityLabel = name
        button.accessibilityHint = isFolder ? L("Opens folder. Touch and hold for actions.") : L("Opens preview. Touch and hold for actions.")
        button.accessibilityIdentifier = "file-item-" + itemID
        button.accessibilityCustomActions = actions.map { item in
            UIAccessibilityCustomAction(name: item.title) { [weak coordinator] _ in
                coordinator?.perform(item.id)
                return true
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var open: (() -> Void)?
        var actions: [FileItemMenuAction] = []
        var name = ""

        @objc func activate(_ button: FileItemPressButton) {
            guard !button.didHold else { return }
            open?()
        }

        /// The hold that opens the list is the same touch that can choose from
        /// it: slide onto an action and lift, the way a system menu behaves.
        /// Lifting anywhere else leaves the list up to be tapped.
        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            guard let button = gesture.view as? FileItemPressButton else { return }
            switch gesture.state {
            case .began:
                guard !actions.isEmpty, let window = button.window else { return }
                button.didHold = true
                button.isHighlighted = false
                let menu = FileItemActionList(source: button, name: name, actions: actions)
                button.actionList = menu
                window.addSubview(menu)
                menu.frame = window.bounds
                menu.layoutIfNeeded()
                menu.appear()
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                UIAccessibility.post(notification: .screenChanged, argument: menu.firstAction)
            case .changed:
                button.actionList?.highlightAction(at: gesture.location(in: button.actionList))
            case .ended:
                button.actionList?.chooseHighlightedAction()
            case .cancelled, .failed:
                button.actionList?.highlightAction(at: nil)
            default:
                break
            }
        }

        func perform(_ id: String) { actions.first { $0.id == id }?.perform() }
    }
}

final class FileItemPressButton: UIButton {
    var didHold = false
    weak var actionList: FileItemActionList?

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        didHold = false
        return super.beginTracking(touch, with: event)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { actionList?.dismiss() }
    }
}

/// An action list added directly to the window rather than a context-menu
/// interaction: it is drawn, placed and dismissed here, so a SwiftUI refresh
/// underneath cannot take it away. It is dressed like a system menu.
final class FileItemActionList: UIControl {
    private weak var source: UIView?
    private let sourceRect: CGRect?
    private let shadow = UIView()
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var actionButtons: [UIButton] = []
    private var pressedAction: UIButton?
    private var laidOut = false
    private var leaving = false
    private let selectionFeedback = UISelectionFeedbackGenerator()
    var firstAction: UIView? { actionButtons.first }

    init(source: UIView, name: String, actions: [FileItemMenuAction], sourceRect: CGRect? = nil) {
        self.source = source
        self.sourceRect = sourceRect
        super.init(frame: .zero)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // A light dim, as behind a system menu: the page stays readable.
        backgroundColor = UIColor.black.withAlphaComponent(0.08)
        accessibilityViewIsModal = true
        accessibilityIdentifier = "file-actions"
        addTarget(self, action: #selector(dismiss), for: .touchUpInside)

        // Styled after the system menu: a frosted panel with large continuous
        // corners. The panel clips to its corners, so its shadow lives on a
        // separate view that follows it.
        shadow.isUserInteractionEnabled = false
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.18
        shadow.layer.shadowRadius = 24
        shadow.layer.shadowOffset = CGSize(width: 0, height: 8)
        addSubview(shadow)
        scroll.backgroundColor = .clear
        scroll.layer.cornerRadius = 20
        scroll.layer.cornerCurve = .continuous
        scroll.clipsToBounds = true
        // A hairline edge so the panel does not merge into a dark page.
        scroll.layer.borderWidth = 1 / UIScreen.main.scale
        scroll.layer.borderColor = UIColor.separator.withAlphaComponent(0.4).cgColor
        scroll.alwaysBounceVertical = false
        scroll.showsVerticalScrollIndicator = false
        let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        material.isUserInteractionEnabled = false
        material.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(material)
        addSubview(scroll)
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            material.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            material.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
            material.topAnchor.constraint(equalTo: scroll.frameLayoutGuide.topAnchor),
            material.bottomAnchor.constraint(equalTo: scroll.frameLayoutGuide.bottomAnchor),
        ])
        // Which item the actions belong to. The list covers the row it came
        // from, so without the name there is nothing on screen saying so.
        stack.addArrangedSubview(header(name))
        stack.addArrangedSubview(separator())
        for (index, item) in actions.enumerated() {
            // Rows run together; only the destructive action is set apart, the
            // way a system menu groups it.
            if index > 0 && item.destructive { stack.addArrangedSubview(groupGap()) }
            let button = UIButton(type: .system)
            var configuration = UIButton.Configuration.plain()
            configuration.title = item.title
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .preferredFont(forTextStyle: .body)
                return attributes
            }
            configuration.image = FileItemActionList.icon(item.icon)
            configuration.imagePadding = 10
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 16)
            configuration.baseForegroundColor = item.destructive ? .systemRed : .label
            button.configuration = configuration
            button.contentHorizontalAlignment = .leading
            button.accessibilityIdentifier = "file-action-" + item.id
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in
                self?.dismiss()
                item.perform()
            }, for: .primaryActionTriggered)
            actionButtons.append(button)
            stack.addArrangedSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Every icon in the same fixed column, so titles start at one edge
    /// whatever the symbol's own width.
    static func icon(_ name: String) -> UIImage? {
        guard let symbol = UIImage(systemName: name,
                                   withConfiguration: UIImage.SymbolConfiguration(textStyle: .body)) else { return nil }
        let box = CGSize(width: 26, height: max(22, symbol.size.height))
        return UIGraphicsImageRenderer(size: box).image { _ in
            symbol.draw(at: CGPoint(x: (box.width - symbol.size.width) / 2, y: (box.height - symbol.size.height) / 2))
        }.withRenderingMode(.alwaysTemplate)
    }

    private func header(_ name: String) -> UIView {
        let label = UILabel()
        label.text = name
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingMiddle
        label.isAccessibilityElement = false
        let holder = UIView()
        holder.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16),
            label.topAnchor.constraint(equalTo: holder.topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -8),
        ])
        return holder
    }

    private func separator() -> UIView {
        let line = UIView()
        line.backgroundColor = .separator
        line.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale).isActive = true
        return line
    }

    /// The band a system menu puts between groups of actions.
    private func groupGap() -> UIView {
        let gap = UIView()
        gap.backgroundColor = UIColor.label.withAlphaComponent(0.06)
        gap.heightAnchor.constraint(equalToConstant: 8).isActive = true
        return gap
    }

    /// Grows out of the item rather than appearing whole, so the list reads as
    /// belonging to what was held.
    func appear() {
        alpha = 0
        scroll.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        shadow.transform = scroll.transform
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 1
            self.scroll.transform = .identity
            self.shadow.transform = .identity
        }
        selectionFeedback.prepare()
    }

    /// The finger that opened the list is still down: mark what it is over.
    func highlightAction(at point: CGPoint?) {
        let target = point.flatMap { location in
            actionButtons.first { $0.convert($0.bounds, to: self).contains(location) }
        }
        guard target !== pressedAction else { return }
        pressedAction?.backgroundColor = .clear
        target?.backgroundColor = UIColor.label.withAlphaComponent(0.1)
        pressedAction = target
        if target != nil { selectionFeedback.selectionChanged() }
    }

    /// Lifting over an action takes it. Lifting anywhere else leaves the list
    /// standing, to be tapped.
    func chooseHighlightedAction() {
        guard let pressedAction else { return }
        pressedAction.sendActions(for: .primaryActionTriggered)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let source, source.window === window else { dismiss(); return }
        let safe = bounds.inset(by: safeAreaInsets).insetBy(dx: 12, dy: 12)
        let anchor = source.convert(sourceRect ?? source.bounds, to: self)
        let width = min(250, safe.width)
        let contentHeight = stack.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let height = min(contentHeight, safe.height)
        let below = anchor.maxY + 6
        let y = below + height <= safe.maxY ? below : anchor.minY - height - 6
        let frame = CGRect(x: min(max(anchor.minX, safe.minX), safe.maxX - width),
                           y: min(max(y, safe.minY), safe.maxY - height), width: width, height: height)
        // The appearance animation drives the transform; setting the frame
        // while it runs would fight it.
        shadow.bounds.size = frame.size
        shadow.center = CGPoint(x: frame.midX, y: frame.midY)
        shadow.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: frame.size), cornerRadius: 20).cgPath
        guard !laidOut else { scroll.bounds.size = frame.size; scroll.center = CGPoint(x: frame.midX, y: frame.midY); return }
        laidOut = true
        scroll.frame = frame
    }

    @objc func dismiss() {
        guard !leaving else { return }
        leaving = true
        isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.14, animations: { self.alpha = 0 }) { _ in
            self.removeFromSuperview()
        }
        UIAccessibility.post(notification: .screenChanged, argument: source)
    }

    override func accessibilityPerformEscape() -> Bool { dismiss(); return true }
}

/// A photo or video to show full screen, and the cover that stands in for it
/// until the file itself has loaded.
struct ShownMedia: Identifiable {
    let object: DriveObject
    let cover: UIImage?
    var id: String { object.id }
}

/// The gallery owns interaction and presentation; each source owns its reads.
@MainActor
enum MediaGalleryItem {
    case file(DriveObject)
    case network(NetworkMediaSource, NetworkPreviewStore)

    var id: String {
        switch self { case .file(let object): object.id; case .network(let source, _): source.entry.path }
    }
    var displayName: String {
        switch self { case .file(let object): object.displayName; case .network(let source, _): source.entry.name }
    }
    var kind: String {
        switch self {
        case .file(let object): object.previewKind
        case .network(let source, _): source.entry.isImage ? "image" : source.entry.isAudio ? "audio" : "video"
        }
    }
    var size: Int64 {
        switch self { case .file(let object): object.size; case .network(let source, _): source.entry.size }
    }
    var modifiedAt: Date? {
        switch self {
        case .file(let object): object.modifiedAt
        case .network(let source, _): source.entry.modifiedAt == 0 ? nil : Date(timeIntervalSince1970: Double(source.entry.modifiedAt) / 1_000_000_000)
        }
    }
    var storageKey: String {
        switch self { case .file(let object): object.storageKey; case .network(let source, _): source.cacheKey }
    }
}

@MainActor
struct MediaGallerySession: Identifiable {
    let id = UUID()
    let initial: MediaGalleryItem
    let items: [MediaGalleryItem]

    init(initial: DriveObject, items: [DriveObject]) {
        self.initial = .file(initial)
        self.items = items.map(MediaGalleryItem.file)
    }
    init(initial: NetworkMediaSource, items: [NetworkMediaSource], previews: NetworkPreviewStore) {
        self.initial = .network(initial, previews)
        self.items = items.map { .network($0, previews) }
    }
}

/// Native paging keeps the outgoing and incoming pages on screen throughout a drag.
struct MediaGalleryScreen: View {
    @State private var items: [MediaGalleryItem]
    @Binding private var selectionID: String?
    /// The list's ticked items while it is selecting; nil otherwise.
    private let chosen: Binding<Set<String>>?
    let actions: (MediaGalleryItem) -> [FileItemMenuAction]
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    private let originalItems: [MediaGalleryItem]
    @State private var draggingToDismiss = false
    // The exit button and file information appear together: briefly on opening,
    // and on each tap. A swipe, sideways or down, hides them until the next tap.
    @State private var controlsVisible = true
    @State private var controlsInteraction = 0

    init(session: MediaGallerySession, selectionID: Binding<String?>, chosen: Binding<Set<String>>? = nil,
         actions: @escaping (MediaGalleryItem) -> [FileItemMenuAction]) {
        let items = session.items.contains(where: { $0.id == session.initial.id }) ? session.items : [session.initial]
        _items = State(initialValue: items)
        _selectionID = selectionID
        self.chosen = chosen
        originalItems = items
        self.actions = actions
        _index = State(initialValue: items.firstIndex(where: { $0.id == session.initial.id }) ?? 0)
    }

    var body: some View {
        MediaGalleryPager(items: items, model: model, index: $index, dragging: $draggingToDismiss, dismiss: finishSwipeDismissal,
                          tapped: revealControls, swiped: hideControls, actions: galleryActions)
            .id(items.map(\.id))
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                HStack(spacing: 0) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.white.opacity(0.9), .black.opacity(0.35))
                            .frame(width: 60, height: 60)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Close viewer"))
                    if let object = currentObject { MediaInfoLabel(object: object) }
                    Spacer(minLength: 0)
                }
                .padding(5)
                .padding(.trailing, chosen == nil ? 0 : 60)
                .opacity(controlsShown ? 1 : 0)
                .allowsHitTesting(controlsShown)
                .accessibilityHidden(!controlsShown)
            }
            .overlay(alignment: .topTrailing) {
                // Stays while the other controls hide, so files can be ticked while paging.
                if let chosen, let currentID, !draggingToDismiss {
                    SelectionBox(chosen: chosen, id: currentID)
                        .frame(width: 60, height: 60)
                        .padding(5)
                        // Below the volume control the system player keeps in this corner.
                        .padding(.top, currentObject?.kind == "image" ? 0 : 56)
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = model.toast { ToastLabel(text: toast) }
            }
            .onAppear { model.mediaViewerPresented = true }
            .onDisappear { model.mediaViewerPresented = false }
            .onChange(of: currentID, initial: true) { _, id in selectionID = id }
            .onChange(of: draggingToDismiss) { _, dragging in
                if dragging { hideControls() }
            }
            .task(id: controlsInteraction) {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                controlsVisible = false
            }
            .accessibilityAction(.escape) { dismiss() }
            .alert(L("LifeDrive"), isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                Button(L("OK")) { model.message = nil }
            } message: { Text(model.message ?? "") }
    }

    private func finishSwipeDismissal() {
        // UIKit has already moved the media offscreen over the visible Files list.
        // Remove the clear cover without a second modal slide animation.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { dismiss() }
    }

    private var currentObject: MediaGalleryItem? {
        items.indices.contains(index) ? items[index] : nil
    }

    private var currentID: String? { currentObject?.id }

    private var controlsShown: Bool { controlsVisible && !draggingToDismiss }

    private func galleryActions(for object: MediaGalleryItem) -> [FileItemMenuAction] {
        actions(object).map { action in
            guard action.id == "trash", case .file(let file) = object else { return action }
            return FileItemMenuAction(id: action.id, title: action.title, icon: action.icon, destructive: true) {
                Task { @MainActor in
                    await model.trash(file, optimistic: { removed in
                        guard let position = items.firstIndex(where: { $0.id == removed.id }) else { return }
                        // Advance before the request; the Files list is already optimistic.
                        guard position + 1 < items.count else { dismiss(); return }
                        items.remove(at: position)
                        index = position
                    }, settled: { removed, succeeded in
                        guard !succeeded, !items.contains(where: { $0.id == removed.id }) else { return }
                        // Restore only the refused deletion, preserving subsequent deletes
                        // and whichever photo the user has since navigated to.
                        let currentID = items.indices.contains(index) ? items[index].id : nil
                        let retained = Set(items.map(\.id)).union([removed.id])
                        items = originalItems.filter { retained.contains($0.id) }
                        index = items.firstIndex(where: { $0.id == currentID }) ?? 0
                    })
                }
            }
        }
    }

    private func revealControls() { controlsVisible = true; controlsInteraction += 1 }
    private func hideControls() { controlsVisible = false }
}

/// Name, size and date of the photo or video on screen, beside the exit button.
/// The date is absent when the node reports none.
private struct MediaInfoLabel: View {
    let object: MediaGalleryItem

    private var details: String {
        var parts = [ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file)]
        if let modified = object.modifiedAt { parts.append(modified.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(object.displayName).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text(details).font(.caption)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

private struct MediaGalleryPager: UIViewControllerRepresentable {
    let items: [MediaGalleryItem]
    let model: AppModel
    @Binding var index: Int
    @Binding var dragging: Bool
    let dismiss: () -> Void
    let tapped: () -> Void
    let swiped: () -> Void
    let actions: (MediaGalleryItem) -> [FileItemMenuAction]

    func makeUIViewController(context: Context) -> MediaPagingController {
        let controller = MediaPagingController(items: items, model: model, index: index, selected: { index = $0 }, dismiss: dismiss, actions: actions)
        controller.dragChanged = { dragging = $0 }
        controller.tapped = tapped
        controller.swiped = swiped
        return controller
    }

    func updateUIViewController(_ controller: MediaPagingController, context: Context) {
        controller.selected = { index = $0 }
        controller.dismissViewer = dismiss
        controller.dragChanged = { dragging = $0 }
        controller.tapped = tapped
        controller.swiped = swiped
        controller.actions = actions
        controller.show(index)
    }
}

/// Only the current page and its two neighbours are retained. UIKit moves their
/// existing views directly; no decoding or SwiftUI reconstruction happens per frame.
private final class MediaPagingController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let items: [MediaGalleryItem]
    private let model: AppModel
    private let paging = MediaPagingScrollView()
    private let mediaContainer = UIView()
    private let backdrop = UIView()
    private var movingMedia = false
    private var pages: [Int: UIHostingController<MediaGalleryPage>] = [:]
    private var states: [Int: MediaPageState] = [:]
    private var current: Int
    private var destination: Int
    private var pageSize: CGSize = .zero
    var selected: (Int) -> Void
    var dismissViewer: () -> Void
    var dragChanged: (Bool) -> Void = { _ in }
    var tapped: () -> Void = { }
    var swiped: () -> Void = { }
    var actions: (MediaGalleryItem) -> [FileItemMenuAction]
    private weak var actionList: FileItemActionList?

    init(items: [MediaGalleryItem], model: AppModel, index: Int, selected: @escaping (Int) -> Void, dismiss: @escaping () -> Void,
         actions: @escaping (MediaGalleryItem) -> [FileItemMenuAction]) {
        self.items = items
        self.model = model
        current = index
        destination = index
        self.selected = selected
        dismissViewer = dismiss
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Keep only one opaque layer, so a downward drag reveals the live list.
        view.backgroundColor = .clear
        view.isOpaque = false
        backdrop.backgroundColor = .black
        backdrop.isUserInteractionEnabled = false
        view.addSubview(backdrop)
        paging.backgroundColor = .clear
        paging.isOpaque = false
        paging.delegate = self
        paging.isPagingEnabled = true
        paging.showsHorizontalScrollIndicator = false
        paging.showsVerticalScrollIndicator = false
        paging.contentInsetAdjustmentBehavior = .never
        paging.panGestureRecognizer.maximumNumberOfTouches = 1
        paging.canBeginPaging = { [weak self] point in
            guard let self else { return false }
            if (self.items[self.current].kind == "video" || self.items[self.current].kind == "audio") {
                return point.y > self.view.safeAreaInsets.top + 64 && point.y < self.paging.bounds.height - self.view.safeAreaInsets.bottom - 100
            }
            return true
        }
        view.clipsToBounds = true
        view.addSubview(mediaContainer)
        mediaContainer.addSubview(paging)
        let swipeDown = UIPanGestureRecognizer(target: self, action: #selector(handleSwipeDown(_:)))
        swipeDown.maximumNumberOfTouches = 1
        swipeDown.delegate = self
        view.addGestureRecognizer(swipeDown)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(showActions(_:)))
        hold.minimumPressDuration = 0.45
        hold.numberOfTouchesRequired = 1
        hold.delegate = self
        view.addGestureRecognizer(hold)
        let tap = UITapGestureRecognizer(target: self, action: #selector(revealControls))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)
        retainPages(around: current)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        actionList?.dismiss()
    }

    @objc private func showActions(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let window = view.window else { return }
            let object = items[current]
            let choices = actions(object)
            guard !choices.isEmpty else { return }
            let point = gesture.location(in: view)
            let menu = FileItemActionList(source: view, name: object.displayName, actions: choices,
                                          sourceRect: CGRect(origin: point, size: CGSize(width: 1, height: 1)))
            actionList = menu
            window.addSubview(menu)
            menu.frame = window.bounds
            menu.layoutIfNeeded()
            menu.appear()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            UIAccessibility.post(notification: .screenChanged, argument: menu.firstAction)
        case .changed:
            actionList?.highlightAction(at: gesture.location(in: actionList))
        case .ended:
            actionList?.chooseHighlightedAction()
        case .cancelled, .failed:
            actionList?.highlightAction(at: nil)
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Leave controls and zoomed-photo panning with their native recognizers.
        var target = touch.view
        while let current = target, current !== view {
            if current is UIControl { return false }
            if gestureRecognizer is UIPanGestureRecognizer, let image = current as? ZoomingImageView,
               image.zoomScale > image.minimumZoomScale + 0.001 || image.isZooming { return false }
            target = current.superview
        }
        if (items[current].kind == "video" || items[current].kind == "audio") {
            let point = touch.location(in: view)
            return point.y > view.safeAreaInsets.top + 64 && point.y < view.bounds.height - view.safeAreaInsets.bottom - 100
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !movingMedia, actionList == nil, !paging.isDragging, !paging.isDecelerating, destination == current else { return false }
        if gestureRecognizer is UILongPressGestureRecognizer || gestureRecognizer is UITapGestureRecognizer { return true }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: view)
        return velocity.y > abs(velocity.x) * 1.25
    }

    @objc private func revealControls() { tapped() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // A reveal tap observes the player's tap or photo zoom without taking it over.
        gestureRecognizer is UITapGestureRecognizer
    }

    @objc private func handleSwipeDown(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .began, .changed:
            if !movingMedia { dragChanged(true) }
            movingMedia = true
            paging.isScrollEnabled = false
            let distance = max(0, translation.y)
            // Match Tweet-iOS: reveal the list through a dim backdrop as the
            // media moves, reaching 80% opacity at 35% of the viewport height.
            let backdropProgress = min(1, distance / max(1, view.bounds.height * 0.35))
            backdrop.alpha = 1 - 0.2 * backdropProgress
            let progress = min(1, distance / max(1, view.bounds.height * 0.65))
            let scale = UIAccessibility.isReduceMotionEnabled ? 1 : 1 - progress * 0.25
            mediaContainer.transform = CGAffineTransform(translationX: 0, y: distance).scaledBy(x: scale, y: scale)
        case .ended:
            if translation.y >= 96 && translation.y > abs(translation.x) * 1.25 {
                UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18, animations: {
                    self.mediaContainer.transform = CGAffineTransform(translationX: 0, y: self.view.bounds.height).scaledBy(x: 0.75, y: 0.75)
                    self.mediaContainer.alpha = 0
                    self.backdrop.alpha = 0
                }, completion: { _ in self.dismissViewer() })
            } else { restoreMediaPosition() }
        case .cancelled, .failed:
            restoreMediaPosition()
        default: break
        }
    }

    private func restoreMediaPosition() {
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3, delay: 0,
                       usingSpringWithDamping: 0.85, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.mediaContainer.transform = .identity
            self.backdrop.alpha = 1
        } completion: { _ in
            self.movingMedia = false
            self.paging.isScrollEnabled = true
            self.dragChanged(false)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let resized = pageSize != view.bounds.size
        backdrop.frame = view.bounds
        mediaContainer.bounds = view.bounds
        mediaContainer.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        paging.frame = mediaContainer.bounds
        pageSize = view.bounds.size
        paging.contentSize = CGSize(width: pageSize.width * CGFloat(items.count), height: pageSize.height)
        layoutPages()
        if resized {
            // Rotation keeps the selected item aligned instead of stopping between pages.
            paging.setContentOffset(CGPoint(x: CGFloat(current) * pageSize.width, y: 0), animated: false)
            destination = current
        }
    }

    func show(_ index: Int) {
        guard !movingMedia, items.indices.contains(index), index != destination, !paging.isDragging, !paging.isDecelerating else { return }
        // Finish one button transition before starting the next, retaining its origin.
        guard destination == current else { return }
        destination = index
        retainPages(around: index, retaining: current)
        paging.setContentOffset(CGPoint(x: CGFloat(index) * pageSize.width, y: 0), animated: !UIAccessibility.isReduceMotionEnabled)
        if UIAccessibility.isReduceMotionEnabled { settled(notify: false) }
    }

    private func retainPages(around index: Int, retaining origin: Int? = nil) {
        var wanted = Set(max(0, index - 1)...min(items.count - 1, index + 1))
        if let origin { wanted.insert(origin) }
        for key in Array(pages.keys) where !wanted.contains(key) {
            states[key]?.active = false
            let page = pages.removeValue(forKey: key)!
            page.willMove(toParent: nil)
            page.view.removeFromSuperview()
            page.removeFromParent()
            states[key] = nil
        }
        for key in wanted where pages[key] == nil {
            let state = MediaPageState(active: key == current)
            states[key] = state
            // The snapshot already follows the chosen ascending/descending sort.
            let upcoming = Array(items.dropFirst(key + 1).lazy.filter { $0.kind == "image" || $0.kind == "video" }.prefix(2))
            let page = UIHostingController(rootView: MediaGalleryPage(object: items[key], upcoming: upcoming, model: model, state: state,
                cacheReady: { [weak self] object in
                    guard let self else { return }
                    for (index, state) in self.states where self.items[index].storageKey == object.storageKey {
                        state.cacheRevision += 1
                    }
                }))
            page.view.backgroundColor = .clear
            page.view.isOpaque = false
            addChild(page)
            paging.addSubview(page.view)
            page.didMove(toParent: self)
            pages[key] = page
        }
        layoutPages()
    }

    private func layoutPages() {
        for (index, page) in pages {
            page.view.frame = CGRect(x: CGFloat(index) * pageSize.width, y: 0, width: pageSize.width, height: pageSize.height)
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        destination = current
        swiped()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard pageSize.width > 0 else { return }
        // A flick advances at most one item; both possible targets are already mounted.
        let proposed = Int((targetContentOffset.pointee.x / pageSize.width).rounded())
        let target = min(min(items.count - 1, current + 1), max(max(0, current - 1), proposed))
        targetContentOffset.pointee.x = CGFloat(target) * pageSize.width
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settled() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { settled() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settled() }
    }

    private func settled(notify: Bool = true) {
        guard pageSize.width > 0 else { return }
        current = min(items.count - 1, max(0, Int((paging.contentOffset.x / pageSize.width).rounded())))
        destination = current
        for (index, state) in states { state.active = index == current }
        retainPages(around: current)
        if notify { selected(current) }
    }
}

private final class MediaPagingScrollView: UIScrollView {
    var canBeginPaging: (CGPoint) -> Bool = { _ in true }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        let velocity = panGestureRecognizer.velocity(in: self)
        let point = panGestureRecognizer.location(in: self)
        guard abs(velocity.x) > abs(velocity.y), canBeginPaging(CGPoint(x: point.x - bounds.minX, y: point.y)) else { return false }
        var target = hitTest(point, with: nil)
        while let current = target, current !== self {
            if current is UIControl { return false }
            if let image = current as? ZoomingImageView, image.zoomScale > image.minimumZoomScale + 0.001 { return false }
            target = current.superview
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

private final class MediaPageState: ObservableObject {
    @Published var active: Bool
    @Published var cacheRevision = 0
    init(active: Bool) { self.active = active }
}

private struct MediaGalleryPage: View {
    let object: MediaGalleryItem
    let upcoming: [MediaGalleryItem]
    let model: AppModel
    @ObservedObject var state: MediaPageState
    let cacheReady: (DriveObject) -> Void
    @State private var cover: UIImage?

    var body: some View {
        Group {
            switch object {
            case .file(let file):
                let upcomingFiles = upcoming.compactMap { item -> DriveObject? in
                    if case .file(let next) = item { return next }
                    return nil
                }
                if file.previewKind == "video" {
                    VideoPlayerScreen(shown: ShownMedia(object: file, cover: cover ?? model.previewHandoff(for: file)), active: state.active, upcoming: upcomingFiles, cacheReady: cacheReady)
                } else {
                    ImageScreen(object: file, active: state.active, upcoming: upcomingFiles, cacheRevision: state.cacheRevision, cacheReady: cacheReady)
                }
            case .network(let source, let previews):
                NetworkMediaPage(source: source, store: previews, active: state.active)
            }
        }
        .environmentObject(model)
        .task {
            guard case .file(let file) = object, file.previewKind == "video" else { return }
            let ready = await ThumbnailStore.shared.readyCover(for: file)
            guard !Task.isCancelled else { return }
            cover = ready
        }
    }
}

/// Adjacent pages may warm derivatives or reuse originals already on disk.
/// Only selecting a page starts a new original-file download.
@MainActor
private func preloadMedia(after current: DriveObject, upcoming: [DriveObject], model: AppModel, cacheReady: (DriveObject) -> Void) async {
    guard let identity = model.identity else { return }
    for object in upcoming {
        guard !Task.isCancelled, model.identity?.cacheIdentity == identity.cacheIdentity else { return }
        if await FileCache.shared.completedCopy(of: object) != nil {
            guard !Task.isCancelled, model.identity?.cacheIdentity == identity.cacheIdentity else { return }
            cacheReady(object)
        } else {
            _ = await model.previewThumbnail(for: object, prefetch: true)
        }
    }
}

private struct ImageLoadRequest: Equatable {
    let active: Bool
    let cacheRevision: Int
}

/// Cached originals are decoded directly; only a cache miss uses a cover while
/// fetching the full photograph. Neighboring pages also react to preload completion.
private struct ImageScreen: View {
    let object: DriveObject
    let active: Bool
    let upcoming: [DriveObject]
    let cacheRevision: Int
    let cacheReady: (DriveObject) -> Void

    @EnvironmentObject private var model: AppModel
    @State private var full: UIImage?
    @State private var loading = true
    @State private var cover: UIImage?
    @State private var downloadProgress: Double? = 0
    @State private var preparationID = UUID()

    private var loadRequest: ImageLoadRequest { ImageLoadRequest(active: active, cacheRevision: cacheRevision) }
    // Keep the displayed derivative until the full image can replace it.
    private var fallbackCover: UIImage? { cover ?? model.previewHandoff(for: object) }

    var body: some View {
        ZStack {
            Color.clear.ignoresSafeArea()
            picture
            if active && loading && full == nil && fallbackCover == nil {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .overlay(alignment: .bottom) {
            if active && loading && full == nil { MediaPreparationProgress(progress: downloadProgress) }
        }
        .task(id: loadRequest) {
            guard full == nil, let identity = model.identity?.cacheIdentity else { return }
            let requestID = UUID(); preparationID = requestID
            loading = true; downloadProgress = 0
            defer { if preparationID == requestID { loading = false } }
            let file: URL
            do {
                if let cached = await FileCache.shared.completedCopy(of: object) {
                    file = cached
                } else {
                    let fallback = await ThumbnailStore.shared.readyCover(for: object)
                    try Task.checkCancellation()
                    cover = fallback
                    guard active else { return }
                    file = try await model.cachedCopy(of: object, progress: { received, total in
                        guard preparationID == requestID, active, !Task.isCancelled else { return }
                        downloadProgress = total > 0 ? min(1, Double(received) / Double(total)) : nil
                    })
                }
                try Task.checkCancellation()
                downloadProgress = 1
            } catch {
                if active && !Task.isCancelled {
                    model.showToast(fallbackCover == nil ? L("This picture could not be loaded from your node.")
                                                       : L("The full picture could not be loaded from your node."))
                }
                return
            }
            // Off the main actor: decoding a twelve-megapixel photograph there
            // is a visible stall on the very frame this screen appears.
            let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                if let data = try? Data(contentsOf: file), let image = UIImage(data: data)?.preparingForDisplay() { return image }
                // RAW images can be recognized by ImageIO even when UIImage has no decoder.
                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 4096,
                        kCGImageSourceShouldCacheImmediately: true,
                      ] as CFDictionary) else { return nil as UIImage? }
                return UIImage(cgImage: image)
            }.value
            guard !Task.isCancelled, model.identity?.cacheIdentity == identity else { return }
            if let decoded {
                full = decoded
                await ThumbnailStore.shared.savePhotoPreview(for: object, from: decoded)
            } else if active { model.showToast(L("This picture could not be shown.")) }
        }
        .task(id: active && full != nil) {
            guard active, full != nil else { return }
            await preloadMedia(after: object, upcoming: upcoming, model: model, cacheReady: cacheReady)
        }
    }

    @ViewBuilder
    private var picture: some View {
        ZoomableImage(image: full ?? fallbackCover)
            .ignoresSafeArea()
    }
}

/// A photograph to pinch, pan and double-tap, on UIScrollView: the platform's
/// own photo zooming, with deceleration and bounce at the edges, which a
/// SwiftUI scale effect had neither of and could not pan at all.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage?

    func makeUIView(context: Context) -> ZoomingImageView { ZoomingImageView(image: image) }

    func updateUIView(_ view: ZoomingImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

final class ZoomingImageView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var fitted: CGSize = .zero

    var image: UIImage? {
        get { imageView.image }
        set { imageView.image = newValue; setNeedsLayout() }
    }

    init(image: UIImage?) {
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        self.image = image
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // At fitted size the outer pager owns dragging. Pinch and double-tap
        // remain native; once zoomed, this scroll view owns panning instead.
        if gestureRecognizer === panGestureRecognizer && zoomScale <= minimumZoomScale + 0.001 { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = image?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        // A picture of the same shape takes the old one's place at the current
        // zoom; a different shape, or a rotation, starts over at the whole picture.
        if abs(target.width - fitted.width) > 0.5 || abs(target.height - fitted.height) > 0.5 {
            zoomScale = 1
            fitted = target
            imageView.frame = CGRect(origin: .zero, size: target)
            contentSize = target
        }
        centerContent()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent() }

    /// Keeps a picture smaller than the screen in the middle of it.
    private func centerContent() {
        let horizontal = max(0, (bounds.width - contentSize.width) / 2)
        let vertical = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    /// Zooms in on the tapped point, or back out to the whole picture.
    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let point = gesture.location(in: imageView)
        let scale: CGFloat = 2.5
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}

/// Full-screen playback. The poster shows the moment the screen opens and until
/// the first frames play; only a video without a poster shows a spinner. The
/// stream plays what the phone already has straight from the file cache and
/// fetches the rest from the node (see VideoStream). A failure keeps the poster
/// and says so in a toast.
private struct VideoPlayerScreen: View {
    let shown: ShownMedia
    let active: Bool
    let upcoming: [DriveObject]
    let cacheReady: (DriveObject) -> Void

    @EnvironmentObject private var model: AppModel
    // Held, not built in body. Constructing the player inside body made a new
    // one on every re-render, which is why playback would not have survived one.
    @State private var player: AVPlayer?
    // The stream owns the resource loader that feeds the player and writes the
    // bytes to the cache. Letting it go would stall playback mid-frame.
    @State private var stream: VideoStream?
    @State private var playing = false
    // Separate from playing: the cover gives way to the film for good, while
    // the spinner comes back whenever playback is waiting for bytes.
    @State private var buffering = true
    @State private var failed = false

    var body: some View {
        if active && VLCVideoView.supports(shown.object.displayName) {
            let object = shown.object
            VLCVideoView(size: object.size, cover: shown.cover) {
                guard let client = model.client(for: object), let scope = model.identity?.cacheIdentity else {
                    throw HproseError.malformedResponse
                }
                let cache = DownloadedContentCache.shared
                let lease = await cache.lease(.file(object))
                return { offset, count in
                    guard model.identity?.cacheIdentity == scope else { throw CancellationError() }
                    defer { withExtendedLifetime(lease) {} }
                    let data = try await cache.fileRange(object, client: client, offset: offset, count: count)
                    try Task.checkCancellation()
                    guard model.identity?.cacheIdentity == scope else { throw CancellationError() }
                    return data
                }
            }
            .id(object.id)
            .ignoresSafeArea()
        } else {
            nativePlayer
        }
    }

    private var nativePlayer: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.ignoresSafeArea()
            GalleryVideoPlayer(player: player)
                .ignoresSafeArea()
            if !playing || buffering {
                if !playing, let cover = shown.cover {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                // The cover is a still of the film, not progress: the spinner
                // sits above it so loading is visible either way.
                if active && buffering && !failed {
                    VideoLoadingSpinner()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: active) {
            guard active else { return }
            playing = false
            buffering = true
            failed = false
            // Playback, so a film is not silenced by the ring switch the way a
            // notification sound should be.
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? AVAudioSession.sharedInstance().setActive(true)
            guard let stream = await model.videoStream(for: shown.object), !Task.isCancelled else {
                if !Task.isCancelled { fail() }
                return
            }
            let item = AVPlayerItem(asset: stream.asset)
            let player = AVPlayer(playerItem: item)
            self.stream = stream
            self.player = player
            // Key-value observation, not a Combine publisher's async values: that
            // sequence drops a change made while nothing is awaiting it, and the
            // move from waiting to playing was dropped, so the poster never left.
            // Each change only wakes this loop, which reads the current state.
            let (changes, changed) = AsyncStream<Void>.makeStream()
            let observations = [
                player.observe(\.timeControlStatus, options: [.initial, .new]) { _, _ in changed.yield() },
                item.observe(\.status, options: [.initial, .new]) { _, _ in changed.yield() },
            ]
            defer {
                observations.forEach { $0.invalidate() }
                changed.finish()
                player.pause()
                player.replaceCurrentItem(with: nil)
                if self.player === player {
                    self.player = nil
                    self.stream = nil
                }
            }
            player.play()
            for await _ in changes {
                if item.status == .failed {
                    fail()
                    return
                }
                if player.timeControlStatus == .playing {
                    playing = true
                    buffering = false
                } else {
                    buffering = item.status == .unknown || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                }
            }
        }
        .task(id: active && playing) {
            guard active, playing else { return }
            await preloadMedia(after: shown.object, upcoming: upcoming, model: model, cacheReady: cacheReady)
        }
        .onChange(of: active) { _, active in
            if !active {
                player?.pause()
                playing = false
                buffering = false
            }
        }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            stream = nil
        }
    }

    private func fail() {
        failed = true
        model.showToast(L("This video could not be loaded from your node."))
    }
}

/// Native playback controls sit inside the pager; viewer gestures exclude controls.
struct GalleryVideoPlayer: UIViewControllerRepresentable {
    let player: AVPlayer?

    func makeCoordinator() -> GalleryPlaybackObserver { GalleryPlaybackObserver() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.view.backgroundColor = .clear
        controller.view.isOpaque = false
        controller.player = player
        context.coordinator.observe(player)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        context.coordinator.observe(player)
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: GalleryPlaybackObserver) {
        coordinator.observe(nil)
        controller.player?.pause()
        controller.player = nil
    }
}

/// One item chosen from the photo library, copied somewhere the uploader can
/// read it. The imported file keeps its original name, which is why this exists
/// rather than loading raw Data and inventing one.
struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .item, shouldAttemptToOpenInPlace: false) { media in
            SentTransferredFile(media.url)
        } importing: { received in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("lifedrive-upload", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(received.file.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: received.file, to: destination)
            return PickedMedia(url: destination)
        }
    }
}

/// Sheet payloads. SwiftUI's `sheet(item:)` needs something Identifiable, and a
/// bare path or tuple is not.
private struct Destination: Identifiable {
    let path: String
    var id: String { path }
    init(_ path: String) { self.path = path }
}

struct Relocation: Identifiable {
    let objects: [DriveObject]
    let copy: Bool
    /// A network-drive item copied into Files; objects is then empty.
    var network: NetworkShareTarget? = nil
    var id: String { "\(copy)-\(objects.map(\.path).joined(separator: "|"))" }

    var subject: String { network?.entry.name ?? (objects.count == 1 ? objects[0].displayName : L("{0} items", objects.count)) }
}

/// Where a move or a copy should land. Every folder in the drive, flat, because
/// a phone has no room for a tree and the paths already read as one. Copy to on a
/// network drive uses this same sheet, so the command looks the same everywhere.
struct FolderPickerView: View {
    let move: Relocation
    var area: DriveArea = .files

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var destination = "/"

    /// Every folder except the ones being moved and anything inside them: a
    /// folder cannot be put into itself. The web client excludes the same set
    /// from its batch destinations.
    private var destinations: [String] {
        let moving = move.objects.filter { $0.isFolder && !(move.copy && $0.isBackup) }.map(\.path)
        return model.folderPaths(in: area).filter { candidate in
            !moving.contains { candidate == $0 || candidate.hasPrefix($0 + "/") }
        }
    }

    var body: some View {
        Form {
            Section {
                Picker(L("Destination"), selection: $destination) {
                    ForEach(destinations, id: \.self) { path in
                        Text(path == "/" ? L("Files") : path).tag(path)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text(L("{0} {1} to", move.copy ? L("Copy") : L("Move"), move.subject))
            }
        }
        .onAppear {
            if case .backup(let root) = area { destination = root }
        }
        .navigationTitle(move.copy ? L("Copy to Files") : L("Move"))
        .navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(move.copy ? L("Paste") : L("Move")) {
                    let target = destination
                    let objects = move.objects
                    let copying = move.copy
                    let network = move.network
                    Task {
                        if let network { model.startNetworkCopy(network, to: target, named: network.entry.name) }
                        else if copying { model.startFileCopy(objects, to: target) }
                        else { await model.move(objects, to: target) }
                    }
                    dismiss()
                }
                .disabled(destination == move.objects.first?.parentPath && !move.copy)
            }
        }
    }
}

struct TrashView: View {
    var backups = false
    @EnvironmentObject private var model: AppModel
    @State private var confirmingEmpty = false
    @State private var confirmedItems: [DriveObject] = []
    /// The confirmation covers a selection rather than the whole trash.
    @State private var deletingSelection = false
    @State private var emptying = false
    @State private var selecting = false
    @State private var chosen: Set<String> = []
    /// One item awaiting permanent deletion, confirmed as on Android.
    @State private var purging: DriveObject?
    @State private var previewing: URL?
    @State private var viewing: MediaGallerySession?
    @State private var viewerSelectionID: String?
    /// A viewer action that runs once the full-screen cover has closed.
    @State private var viewerAction: (() -> Void)?
    /// Trash's own layout. It starts as the shared setting was, so nothing changes until it is used.
    @AppStorage("lifedrive.trash.grid") private var gridView = UserDefaults.standard.object(forKey: "lifedrive.files.grid") as? Bool ?? true

    private var title: String { backups ? L("Backup Trash") : L("Files Trash") }
    private var area: DriveArea { backups ? .backup("/") : .files }
    private var sortPreference: AppModel.SortPreference {
        model.sortPreference(for: "/", area: area, deleted: true)
    }

    private var items: [DriveObject] {
        model.sorted(backups ? model.backupTrash : model.trashed,
                     in: "/", area: area, deleted: true)
    }

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView(L("Trash is empty"), systemImage: "trash",
                                       description: Text(L("Deleted items will appear here.")))
            } else if gridView {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 14, alignment: .top)], spacing: 16) {
                        ForEach(items) { object in
                            ZStack(alignment: .topTrailing) {
                                FileItemLabel(object: object, grid: true, location: object.originalPath)
                                    .onTapGesture { if selecting && object.isFolder { toggle(object) } else { open(object) } }
                                    .contextMenu { if !selecting { actions(for: object) } }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityAction(named: L("Restore")) { Task { await model.restore(object) } }
                                    .accessibilityAction(named: L("Delete permanently")) { purging = object }
                                if selecting { SelectionBox(chosen: $chosen, id: object.id) }
                            }
                            .disabled(model.isChangingFile(object.path, area: backups ? .backup("/") : .files))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            } else {
                List {
                    ForEach(items) { object in
                        HStack(spacing: 12) {
                            FileItemLabel(object: object, grid: false, location: object.originalPath)
                                .onTapGesture { if selecting && object.isFolder { toggle(object) } else { open(object) } }
                            if selecting { SelectionBox(chosen: $chosen, id: object.id) }
                        }
                        .contextMenu { if !selecting { actions(for: object) } }
                        .swipeActions(edge: .trailing) { if !selecting { actions(for: object) } }
                        .disabled(model.isChangingFile(object.path, area: backups ? .backup("/") : .files))
                    }
                }
                .listStyle(.plain)
            }
        }
        .disabled(model.busy)
        .onChange(of: items.map(\.id)) { _, ids in chosen.formIntersection(ids) }
        .quickLookPreview($previewing)
        .fullScreenCover(item: $viewing, onDismiss: {
            let action = viewerAction
            viewerAction = nil
            action?()
        }) { session in
            MediaGalleryScreen(session: session, selectionID: $viewerSelectionID, chosen: selecting ? $chosen : nil) { item in
                guard !selecting, case .file(let object) = item, !model.isChangingFile(object.path, area: area) else { return [] }
                // The trash's own actions, run after the cover closes as in a folder.
                return [
                    FileItemMenuAction(id: "restore", title: L("Restore"), icon: "arrow.uturn.backward") {
                        viewerAction = { Task { await model.restore(object) } }
                        viewing = nil
                    },
                    FileItemMenuAction(id: "purge", title: L("Delete permanently"), icon: "trash.slash", destructive: true) {
                        viewerAction = { purging = object }
                        viewing = nil
                    }
                ]
            }
            .presentationBackground(.clear)
        }
        .navigationTitle(selecting ? (selected.isEmpty ? L("Select items") : L("{0} selected", selected.count)) : title)
        // Selecting swaps the bar's contents in place, under the Select the user just
        // tapped: Select all where Back was, then the selection's actions and Done.
        .navigationBarBackButtonHidden(selecting)
        .toolbar { if selecting { selectionToolbar } else { trashToolbar } }
        .confirmationDialog(L("Delete permanently"), isPresented: Binding(get: { purging != nil }, set: { if !$0 { purging = nil } }),
                            titleVisibility: .visible, presenting: purging) { object in
            Button(L("Delete permanently"), role: .destructive) { Task { await model.purge(object) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: { object in
            Text(L("Permanently delete {0}? This cannot be undone.", object.displayName))
        }
        .confirmationDialog(deletingSelection ? L("Delete permanently") : L("Empty {0}?", title),
                            isPresented: $confirmingEmpty, titleVisibility: .visible) {
            Button(L("Delete {0} item{1}", confirmedItems.count, confirmedItems.count == 1 ? "" : "s"), role: .destructive) {
                let snapshot = confirmedItems
                if deletingSelection { endSelection() }
                emptying = true
                Task {
                    await model.emptyTrash(snapshot, backups: backups)
                    emptying = false
                }
            }
            Button(L("Cancel"), role: .cancel) { confirmedItems = [] }
        } message: {
            Text(L("These items and everything inside their folders will be deleted from {0}. You cannot restore them from Trash afterwards.", title))
        }
        .refreshableWhileVisible { await model.refresh() }
        .task {
            if backups { await model.refreshBackups() }
            else { await model.refresh(automatically: true) }
        }
    }

    /// What the bar acts on, in the order the trash shows them.
    private var selected: [DriveObject] { items.filter { chosen.contains($0.id) } }

    private func toggle(_ object: DriveObject) {
        if chosen.contains(object.id) { chosen.remove(object.id) } else { chosen.insert(object.id) }
    }

    private func endSelection() {
        selecting = false
        chosen = []
    }

    @ToolbarContentBuilder
    private var trashToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if emptying {
                ProgressView().accessibilityLabel(L("Emptying {0}", title))
            } else {
                Button(L("Empty Trash"), role: .destructive) {
                    confirmedItems = items
                    deletingSelection = false
                    confirmingEmpty = true
                }
                .disabled(items.isEmpty || model.busy)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                // A submenu, as in the Files menu.
                Menu {
                    ForEach(AppModel.SortOrder.allCases) { order in
                        Button {
                            model.chooseSort(order, for: "/", area: area, deleted: true)
                        } label: {
                            HStack {
                                Text(L(order.title))
                                Spacer()
                                if sortPreference.order == order {
                                    Image(systemName: sortPreference.ascending ? "arrow.up" : "arrow.down")
                                }
                            }
                        }
                    }
                } label: {
                    Label(L("Sort"), systemImage: "arrow.up.arrow.down")
                }
                Divider()
                Button { gridView.toggle() } label: {
                    Label(gridView ? L("List view") : L("Grid view"),
                          systemImage: gridView ? "list.bullet" : "square.grid.2x2")
                }
                Button { selecting = true } label: { Label(L("Select"), systemImage: "checkmark.square") }
                    .disabled(items.isEmpty)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .accessibilityLabel(L("File options"))
            }
        }
    }

    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            let all = !items.isEmpty && selected.count == items.count
            SelectAllButton(all: all) { chosen = all ? [] : Set(items.map(\.id)) }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                let snapshot = selected
                endSelection()
                Task { await model.restore(snapshot) }
            } label: { Image(systemName: "arrow.uturn.backward") }
                .accessibilityLabel(L("Restore"))
                .disabled(selected.isEmpty || model.busy)
            // Emptying the trash and deleting a selection share the
            // confirmation and the delete-exactly-these snapshot.
            Button(role: .destructive) {
                confirmedItems = selected
                deletingSelection = true
                confirmingEmpty = true
            } label: { Image(systemName: "trash.slash") }
                .accessibilityLabel(L("Delete permanently"))
                .disabled(selected.isEmpty || model.busy)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(L("Done")) { endSelection() }
                .font(.body.weight(.medium))
        }
    }

    /// Photos and videos open in the shared viewer; other files in Quick Look.
    /// Both read the trashed copy itself (DriveObject.readPath).
    private func open(_ object: DriveObject) {
        guard !object.isFolder else { return }
        if object.previewKind == "image" || object.previewKind == "video" {
            viewerSelectionID = object.id
            viewing = MediaGallerySession(initial: object, items: items.filter { !$0.isFolder && ($0.previewKind == "image" || $0.previewKind == "video") })
        } else {
            Task { previewing = await model.localCopy(of: object) }
        }
    }

    /// Restore first, as on Android; it is also the full-swipe action, so a
    /// long swipe can no longer delete permanently without a confirmation.
    @ViewBuilder
    private func actions(for object: DriveObject) -> some View {
        Button { Task { await model.restore(object) } } label: {
            Label(L("Restore"), systemImage: "arrow.uturn.backward")
        }.tint(.green)
        Button(role: .destructive) { purging = object } label: {
            Label(L("Delete permanently"), systemImage: "trash.slash")
        }
    }
}

/// The same facts as the web client's details drawer, for an item in Files or
/// on a network drive.
struct FileDetails: Identifiable {
    let id: String
    let name: String
    let kind: String
    /// Nil for a folder.
    let size: Int64?
    let modified: Date?
    let location: String

    init(_ object: DriveObject) {
        id = object.id
        name = object.displayName
        kind = object.previewKind
        size = object.isFolder ? nil : object.size
        modified = object.modifiedAt ?? object.createdAt
        location = object.parentPath == "/" ? L("Files") : object.parentPath
    }

    /// A network item's path starts at its drive, so the drive's name goes in front.
    init(_ entry: NetworkEntry, drive: NetworkDrive) {
        id = drive.id + ":" + entry.path
        name = entry.name
        kind = entry.previewKind
        size = entry.folder ? nil : entry.size
        modified = entry.modifiedDate
        let parent = (entry.path as NSString).deletingLastPathComponent
        location = drive.name + (parent == "/" ? "" : parent)
    }
}

struct FileDetailsSheet: View {
    let details: FileDetails
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Text(details.name).font(.headline).textSelection(.enabled)
                LabeledContent(L("Kind"), value: L(details.kind))
                if let size = details.size {
                    LabeledContent(L("Size"), value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
                if let date = details.modified {
                    LabeledContent(L("Modified"), value: date.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent(L("Location"), value: details.location)
            }
            .navigationTitle(L("Details"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Sends the file itself to AirDrop, Messages or any app, once a local copy
/// exists. A link is the lighter way to share; this is for the bytes.
private struct FileSendSheet: View {
    let object: DriveObject
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var url: URL?
    @State private var received: Int64 = 0
    @State private var failure: String?
    @State private var reload = 0
    var body: some View {
        Group {
            if let url {
                FileShareSheet(url: url) { dismiss() }
            } else if let failure {
                VStack(spacing: 16) {
                    Text(failure)
                    Button(L("Retry")) { reload += 1 }
                    Button(L("Cancel")) { dismiss() }
                }.padding()
            } else {
                VStack(spacing: 16) {
                    Text(L("Preparing {0}…", object.displayName)).multilineTextAlignment(.center)
                    MediaPreparationProgress(progress: object.size > 0 ? Double(received) / Double(object.size) : nil, tint: .primary)
                        .frame(maxWidth: 320)
                }.padding(40)
            }
        }
        .task(id: "\(object.storageKey):\(reload)") {
            url = nil; failure = nil; received = 0
            do {
                let file = try await model.cachedCopy(of: object) { done, _ in received = done }
                guard !Task.isCancelled else { return }
                url = file
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }
}

private struct FileShareSheet: UIViewControllerRepresentable {
    let url: URL
    let completion: () -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in completion() }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Regular folders and both trash areas share the same covers, typography,
/// dimensions and size labels. The surrounding view supplies its own actions.
private struct FileItemLabel: View {
    let object: DriveObject
    let grid: Bool
    var location: String?

    var body: some View {
        FileBrowserLabel(name: object.displayName,
                         detail: object.isFolder ? nil : ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file),
                         location: location, modifiedAt: object.modifiedAt ?? object.createdAt,
                         isFolder: object.isFolder, grid: grid) { size in
            FileCover(object: object, size: size)
        }
    }
}

/// The picture of a file, or the icon standing in for one.
///
/// Loading happens in `.task`, so it belongs to the row or card: scroll a large
/// folder and the covers still off screen are cancelled rather than queued. Only
/// the kinds that can have a picture ask for one -- see ThumbnailStore, which is
/// careful about what fetching one costs.
struct FileCover: View {
    let object: DriveObject
    var size: CGFloat = 38

    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.fileBrowserCellVisible) private var cellVisible
    @State private var cover: UIImage?
    @State private var loadedKey: String?
    @State private var isVisible = false
    /// The opening lines of a text file, which is what a text file has instead
    /// of a picture. Only at card size: six lines in a 38pt row would be a grey
    /// smudge, and the icon says more.
    @State private var peek: String?

    private var visibleForLoading: Bool { cellVisible ?? isVisible }
    private var canHaveCover: Bool { object.previewKind == "image" || object.previewKind == "video" }
    private var canPeek: Bool { !object.isBackup && size > 60 && TextPeek.reads(object) }
    private var changing: Bool {
        model.isChangingFile(object.originalPath ?? object.path, area: object.isBackup ? .backup("/") : .files)
    }

    var body: some View {
        FileCoverArtwork(cover: cover ?? model.previewHandoff(for: object), peek: peek, kind: object.previewKind, size: size)
        .onChange(of: cover) { _, image in
            if let image { model.rememberPreview(image, for: object) }
        }
        // Keyed on the cache generation as well as the object, so a video whose
        // bytes have just arrived is asked for its cover again instead of
        // keeping the film icon until the app is next launched.
        .onPreviewVisibilityChange { isVisible = $0 }
        .task(id: "\(object.storageKey):\(object.readPath):\(model.mediaGeneration):\(model.mediaViewerPresented):\(changing):\(scenePhase):\(visibleForLoading)") {
            if loadedKey != object.storageKey {
                cover = nil
                peek = nil
                loadedKey = object.storageKey
            }
            guard cellVisible != false, canHaveCover || canPeek else { return }
            if canHaveCover, let cached = await ThumbnailStore.shared.cachedPreview(for: object) {
                cover = cached
                return
            }
            guard cover == nil, peek == nil else { return }
            // A pending rename/trash entry may not yet exist on the node.
            // Retry when it settles instead of caching a premature read error.
            guard !changing, scenePhase == .active, visibleForLoading else { return }
            // Do not start uncached work for cards flashed past during a flick.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if canHaveCover {
                // Also notices a local/background or nearby preview finishing.
                while !Task.isCancelled {
                    if let image = await model.previewThumbnail(for: object) { cover = image; return }
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                }
            } else if let url = await model.coverURL(for: object) {
                peek = await TextPeek.shared.snippet(for: object, at: url, nodeID: model.identity?.nodeID ?? "")
            }
        }
    }

}

/// Shared by Files and network drives so covers, placeholders and folder icons
/// have one layout and one set of styling rules.
struct FileCoverArtwork: View {
    var cover: UIImage?
    var peek: String? = nil
    let kind: String
    let size: CGFloat

    var body: some View {
        ZStack {
            if let cover {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                if kind == "video" {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: size * 0.28))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                }
            } else if let peek {
                Color(.secondarySystemBackground)
                Text(peek)
                    .font(.system(size: size * 0.075, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(6)
            } else {
                if size > 60 { Color.secondary.opacity(0.08) }
                Image(systemName: icon)
                    .font(.system(size: size > 60 ? size * 0.34 : 17))
                    .foregroundStyle((kind == "folder") ? Color.accentColor : .secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 60 ? 12 : 7))
    }

    private var icon: String {
        switch kind {
        case "folder": return "folder.fill"
        case "image": return "photo"
        case "video": return "film"
        case "audio": return "waveform"
        case "pdf": return "doc.richtext"
        default: return "doc"
        }
    }
}

private extension View {
    @ViewBuilder
    func onPreviewVisibilityChange(_ action: @escaping (Bool) -> Void) -> some View {
        if #available(iOS 18.0, *) {
            onScrollVisibilityChange(threshold: 0.01, action)
        } else {
            onAppear { action(true) }.onDisappear { action(false) }
        }
    }
}

/// A non-observable scheduler: scroll callbacks never invalidate FilesView.
/// Build the index once per listing change, and choose neighbors only after
/// the viewport has settled. Cancellation also stops outstanding remote reads.
@MainActor
private final class NearbyPreviewScheduler {
    private var objects: [DriveObject] = []
    private var indices: [String: Int] = [:]
    private var visible: Set<String> = []
    private var identity = ""
    private var active = true
    private var appeared = true
    private var load: ((DriveObject) async -> Void)?
    private var task: Task<Void, Never>?

    func update(objects: [DriveObject], identity: String, active: Bool,
                load: @escaping (DriveObject) async -> Void) {
        if !self.identity.isEmpty, self.identity != identity { visible.removeAll() }
        self.identity = identity
        self.objects = objects
        indices = Dictionary(objects.enumerated().map { ($0.element.id, $0.offset) },
                             uniquingKeysWith: { first, _ in first })
        visible.formIntersection(indices.keys)
        self.active = active
        self.load = load
        schedule()
    }

    func setVisible(_ id: String, _ isVisible: Bool) {
        let changed = isVisible ? visible.insert(id).inserted : visible.remove(id) != nil
        if changed { schedule() }
    }

    func resume() { appeared = true; schedule() }
    func stop() { appeared = false; task?.cancel(); task = nil }

    private func schedule() {
        task?.cancel()
        task = nil
        guard active, appeared, !visible.isEmpty else { return }
        task = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, let load = self.load else { return }
            let positions = self.visible.compactMap { self.indices[$0] }
            var distances: [Int: Int] = [:]
            for position in positions {
                for offset in -4...4 where offset != 0 {
                    let index = position + offset
                    guard self.objects.indices.contains(index),
                          !self.visible.contains(self.objects[index].id) else { continue }
                    distances[index] = min(distances[index] ?? Int.max, abs(offset))
                }
            }
            let neighbors = distances.keys.sorted {
                distances[$0] == distances[$1] ? $0 < $1 : distances[$0]! < distances[$1]!
            }.filter { ["image", "video"].contains(self.objects[$0].previewKind) }
                .prefix(8).map { self.objects[$0] }
            for object in neighbors {
                guard !Task.isCancelled else { return }
                await load(object)
            }
        }
    }
}
