import SwiftUI
import QuickLook

struct NetworkDrive: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let location: String
    let addedAt: Int64
    init(_ row: HproseValue) {
        addedAt = row["added_at"]?.intValue ?? 0
        id = row["id"]?.stringValue ?? ""
        name = row["name"]?.stringValue ?? ""
        location = (row["host"]?.stringValue ?? "") + " / " + (row["share"]?.stringValue ?? "")
    }
}
struct NetworkEntry: Identifiable, Sendable, Codable, Equatable {
    let name: String
    let path: String
    let folder: Bool
    let size: Int64
    let version: String
    let originalDate: Date?
    var id: String { path }
    // The node's version is size:modification-time-in-nanoseconds.
    var modifiedAt: Int64 { Int64(version.split(separator: ":").last.map(String.init) ?? "") ?? 0 }
    init(_ row: HproseValue) {
        name = row["name"]?.stringValue ?? ""
        path = row["path"]?.stringValue ?? ""
        folder = row["folder"]?.boolValue ?? false
        size = Int64(row["size"]?.intValue ?? 0)
        version = row["version"]?.stringValue ?? ""
        originalDate = ["taken_at", "captured_at", "original_date", "created_at"].compactMap { key in
            row[key]?.stringValue.flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        }.first
    }
}

/// A node-owned connection, shared by this person's paired native and web clients.
struct NetworkDrivesView: View {
    var onConnectionsChanged: ((NetworkDrive, NetworkDrive?) -> Void)? = nil
    @StateObject private var connectionActions = NetworkConnectionActions()
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("lifedrive.files.grid") private var gridView = true
    @State private var drives: [NetworkDrive] = []
    @State private var entries: [NetworkEntry] = []
    @State private var selected: NetworkDrive?
    @State private var path = "/"
    @State private var canManage = false
    @State private var busy = false
    @State private var refreshing = false
    @State private var hasListing = false
    @State private var refreshID = UUID()
    @State private var refreshTask: Task<Void, Never>?
    @State private var error = ""
    @State private var progress = ""
    @State private var media: MediaGallerySession?
    @State private var viewerSelectionID: String?
    @State private var viewerReveal: FileBrowserReveal?
    @State private var viewerDownload: NetworkMediaSource?
    @State private var viewerShare: NetworkShareTarget?
    @State private var viewerCopy: NetworkShareTarget?
    @StateObject private var previews = NetworkPreviewStore()
    @State private var warmedWindow = ""
    @State private var warmTask: Task<Void, Never>?
    @State private var sharing: NetworkShareTarget?
    @State private var copying: NetworkShareTarget?
    @State private var preview: URL?
    @State private var temporary: URL?
    @State private var operation: Task<Void, Never>?
    @ScaledMetric(relativeTo: .subheadline) private var pathBarHeight = 44

    init(initialDrive: NetworkDrive? = nil, onConnectionsChanged: ((NetworkDrive, NetworkDrive?) -> Void)? = nil) {
        _selected = State(initialValue: initialDrive)
        self.onConnectionsChanged = onConnectionsChanged
    }

    private struct PathSegment: Identifiable {
        let name: String
        let path: String
        var id: String { path }
    }

    private var pathSegments: [PathSegment] {
        guard selected != nil else { return [] }
        var segments = [PathSegment(name: "/", path: "/")]
        var parent = ""
        for component in path.split(separator: "/") {
            parent += "/" + component
            segments.append(PathSegment(name: String(component), path: parent))
        }
        return segments
    }

    private var sortKey: String { "network:" + (selected?.id ?? "") + ":" + path }
    private var sortPreference: AppModel.SortPreference { model.sortPreference(for: sortKey) }
    private var sortedEntries: [NetworkEntry] {
        let preference = sortPreference
        return entries.sorted { left, right in
            if left.folder != right.folder { return left.folder }
            let comparison: ComparisonResult
            switch preference.order {
            case .originalDate where (left.originalDate?.timeIntervalSince1970 ?? Double(left.modifiedAt) / 1e9) != (right.originalDate?.timeIntervalSince1970 ?? Double(right.modifiedAt) / 1e9):
                comparison = (left.originalDate?.timeIntervalSince1970 ?? Double(left.modifiedAt) / 1e9) < (right.originalDate?.timeIntervalSince1970 ?? Double(right.modifiedAt) / 1e9) ? .orderedAscending : .orderedDescending
            case .date where left.modifiedAt != right.modifiedAt:
                comparison = left.modifiedAt < right.modifiedAt ? .orderedAscending : .orderedDescending
            case .size where left.size != right.size:
                comparison = left.size < right.size ? .orderedAscending : .orderedDescending
            case .kind where left.contentType.identifier != right.contentType.identifier:
                comparison = left.contentType.identifier.localizedStandardCompare(right.contentType.identifier)
            default:
                comparison = left.name.localizedStandardCompare(right.name)
            }
            if comparison == .orderedSame { return left.path < right.path }
            return preference.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !error.isEmpty { Text(error).foregroundStyle(.red).padding().frame(maxWidth: .infinity, alignment: .leading) }
            if busy { ProgressView(progress.isEmpty ? L("Connecting…") : progress).padding() }
            if let selected {
                folderContents(selected)
                    .id(selected.id + ":" + path)
            } else {
                connectionList
            }
        }
        .overlay {
            if refreshing && !hasListing { ProgressView(L("Connecting…")) }
        }
        .fileBrowserAppearance()
        .refreshableWhileVisible { await load() }
        .disabled(busy)
        .safeAreaInset(edge: .top, spacing: 0) {
            if selected != nil && path != "/" { pathBar }
        }
        .modifier(NetworkConnectionDialogs(actions: connectionActions) { original, updated in
            if let index = drives.firstIndex(where: { $0.id == original.id }) {
                if let updated { drives[index] = updated } else { drives.remove(at: index) }
            }
            if selected?.id == original.id { selected = updated }
            onConnectionsChanged?(original, updated)
        })
        .navigationTitle(selected?.name ?? L("Network drives"))
        .navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .navigationBarBackButtonHidden(selected != nil && path != "/")
        .toolbar {
            if selected != nil && path != "/" {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Back"), systemImage: "chevron.left") {
                        navigate(to: (path as NSString).deletingLastPathComponent)
                    }
                    .labelStyle(.iconOnly)
                    .disabled(busy)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if selected != nil {
                        ForEach(AppModel.SortOrder.allCases) { order in
                            Button { model.chooseSort(order, for: sortKey) } label: {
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
                        Divider()
                        Button { gridView.toggle() } label: {
                            Label(gridView ? L("List view") : L("Grid view"), systemImage: gridView ? "list.bullet" : "square.grid.2x2")
                        }
                        Divider()
                    }
                    Button(L("Refresh"), systemImage: "arrow.clockwise") { startRefresh() }.disabled(busy)
                    if busy && operation != nil { Button(L("Cancel"), role: .cancel) { operation?.cancel() } }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .overlay(alignment: .bottomTrailing) {
                            if refreshing && hasListing { ProgressView().controlSize(.mini).allowsHitTesting(false) }
                        }
                }
            }
        }
        .task(id: model.identity?.cacheIdentity) { await load() }
        .onChange(of: model.mediaGeneration) { _, _ in previews.clear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && media == nil { startRefresh() }
        }
        .onDisappear {
            refreshTask?.cancel(); refreshID = UUID(); refreshing = false
            operation?.cancel()
            if preview == nil { cleanTemporary() }
        }
        .onChange(of: model.identity?.cacheIdentity) { _, _ in
            refreshTask?.cancel(); refreshID = UUID(); refreshing = false; hasListing = false
            operation?.cancel(); drives = []; entries = []; selected = nil; canManage = false; preview = nil; media = nil; viewerDownload = nil; viewerShare = nil; viewerCopy = nil; sharing = nil; copying = nil; viewerSelectionID = nil; viewerReveal = nil; previews.clear(); cleanTemporary()
        }
        .fullScreenCover(item: $media, onDismiss: {
            viewerReveal = viewerSelectionID.map { FileBrowserReveal(id: $0) }
            viewerSelectionID = nil
            if let target = viewerCopy {
                viewerCopy = nil
                copying = target
            }
            if let target = viewerShare {
                viewerShare = nil
                sharing = target
            }
            if let source = viewerDownload {
                viewerDownload = nil
                NetworkDownloadManager.shared.add(source.entry, drive: source.drive, model: model)
            }
        }) { session in
            MediaGalleryScreen(session: session, selectionID: $viewerSelectionID) { item in
                guard case .network(let source, _) = item else { return [] }
                return [FileItemMenuAction(id: "share", title: L("Share"), icon: "link") {
                    viewerShare = NetworkShareTarget(drive: source.drive, entry: source.entry)
                    media = nil
                }, FileItemMenuAction(id: "copy-to-files", title: L("Copy to"), icon: "doc.on.doc") {
                    viewerCopy = NetworkShareTarget(drive: source.drive, entry: source.entry)
                    media = nil
                }, FileItemMenuAction(id: "download", title: L("Download"), icon: "arrow.down.to.line") {
                    viewerDownload = source
                    media = nil
                }]
            }
            .presentationBackground(.clear)
        }
        .sheet(item: $copying) { target in
            NavigationStack { NetworkCopyPickerView(target: target) }
        }
        .sheet(item: $sharing) { target in
            NavigationStack { ShareComposerView(object: nil, network: target) }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { _, value in if value == nil { cleanTemporary() } }

    }

    /// Ask once for the covers of the visible window plus one screen further
    /// in the scroll direction, in display order. The node makes these before
    /// the folder's warmed listing, and each ask replaces the previous
    /// window's unfinished ones.
    private func warmCovers(_ first: Int, _ count: Int, _ direction: Int, drive: NetworkDrive) {
        let entries = sortedEntries
        // The listing may have shrunk between the scroll and this ask.
        guard count > 0, first >= 0, first < entries.count else { return }
        let id = "\(drive.id)|\(path)|\(first)|\(count)|\(direction < 0 ? "up" : "down")"
        guard id != warmedWindow else { return }
        warmedWindow = id
        var indexes = Array(first..<min(entries.count, first + count))
        if direction < 0 {
            indexes.append(contentsOf: max(0, first - count)..<first)
        } else {
            let lower = first + count, upper = min(entries.count, first + 2 * count)
            indexes.append(contentsOf: lower..<max(lower, upper))
        }
        let sources = indexes.compactMap { entries.indices.contains($0) ? mediaSource(entries[$0], drive: drive) : nil }
            // Video posters decode frames and read many megabytes; warming them
            // four-wide saturates the share and starves the folder's own
            // listing. They are made when their tile is actually visible.
            .filter { $0.entry.isImage }
        warmTask?.cancel()
        guard let source = sources.first else { return }
        let items = sources.map { ThumbnailItem(path: $0.entry.path, contentID: $0.entry.version) }
        // Scrolling reports a new window with every row it passes. The node
        // serves this phone's requests one at a time, so asking for each would
        // queue the visible cells' own cover re-asks behind a stream of
        // windows already left. Only the window scrolling settles on is asked.
        warmTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await source.warmCovers(items)
        }
    }

    @ViewBuilder
    private func folderContents(_ drive: NetworkDrive) -> some View {
        if entries.isEmpty && hasListing && !busy && error.isEmpty {
            ContentUnavailableView(L("Nothing here yet"), systemImage: "tray")
        } else {
            FileBrowserCollection(entries: sortedEntries.map(FileBrowserEntry.network), grid: gridView,
                                  reveal: viewerReveal, refresh: { await load() },
                                  window: { first, count, direction in
                                      warmCovers(first, count, direction, drive: drive)
                                  },
                                  rowState: { _ in AnyHashable(busy) }) { item in
                if case .network(let entry) = item {
                    entryButton(entry, drive: drive, grid: gridView)
                        .disabled(busy)
                        .allowsHitTesting(!busy)
                }
            }
            .id(gridView)
        }
    }

    private var connectionList: some View {
        List {
            ForEach(drives) { drive in
                Button { selected = drive; navigate(to: "/", changingDrive: true) } label: {
                    NetworkDriveItemLabel(drive: drive, grid: false)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if canManage {
                        Button(L("Rename"), systemImage: "pencil") { connectionActions.rename(drive) }
                        Button(L("Delete Connection"), systemImage: "trash", role: .destructive) { connectionActions.remove(drive) }
                    }
                }
                .swipeActions { if canManage { Button(L("Delete Connection"), role: .destructive) { connectionActions.remove(drive) } } }
            }
            if drives.isEmpty && hasListing && !busy && error.isEmpty { Text(L("No network drives linked yet.")) }
        }.listStyle(.plain)
    }

    private func entryButton(_ entry: NetworkEntry, drive: NetworkDrive, grid: Bool) -> some View {
        FileBrowserLabel(name: entry.name,
                         detail: entry.folder ? nil : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file),
                         isFolder: entry.folder, grid: grid) { size in
            entryCover(entry, drive: drive, size: size)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .allowsHitTesting(false)
        .overlay {
            FileItemPressSurface(itemID: drive.id + ":" + entry.id, name: entry.name,
                                 isFolder: entry.folder, actions: busy ? [] : entryActions(entry, drive: drive)) {
                guard !busy else { return }
                if entry.folder { navigate(to: entry.path) }
                else if let initial = mediaSource(entry, drive: drive) {
                    let sources = sortedEntries.compactMap { mediaSource($0, drive: drive) }
                    media = MediaGallerySession(initial: initial, items: sources, previews: previews)
                } else { perform { await download(entry, from: drive) } }
            }
        }
    }

    private func entryActions(_ entry: NetworkEntry, drive: NetworkDrive) -> [FileItemMenuAction] {
        var actions = [FileItemMenuAction(id: "share", title: L("Share"), icon: "link") {
            sharing = NetworkShareTarget(drive: drive, entry: entry)
        }, FileItemMenuAction(id: "copy-to-files", title: L("Copy to"), icon: "doc.on.doc") {
            copying = NetworkShareTarget(drive: drive, entry: entry)
        }]
        if !entry.folder {
            actions.append(FileItemMenuAction(id: "download", title: L("Download"), icon: "arrow.down.to.line") {
                NetworkDownloadManager.shared.add(entry, drive: drive, model: model)
            })
        }
        return actions
    }

    @ViewBuilder
    private func entryCover(_ entry: NetworkEntry, drive: NetworkDrive, size: CGFloat) -> some View {
        if let source = mediaSource(entry, drive: drive) { NetworkEntryThumbnail(source: source, store: previews, size: size) }
        else { Image(systemName: entry.symbol).frame(width: size, height: size).foregroundStyle(.secondary) }
    }

    private var pathBar: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(pathSegments) { segment in
                            if segment.path.dropFirst().contains("/") {
                                Text("/").foregroundStyle(.secondary).padding(.horizontal, 4)
                                    .accessibilityHidden(true)
                            }
                            Button {
                                navigate(to: segment.path)
                            } label: {
                                // A long folder name ends in an ellipsis so one segment cannot fill the bar.
                                Text(segment.name)
                                    .fontWeight(segment.path == path ? .semibold : .regular)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: 160, alignment: .leading)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 4)
                                    .frame(minHeight: pathBarHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(segment.path == path ? Color.primary : Color.accentColor)
                            .accessibilityLabel(segment.path == "/" ? (selected?.name ?? L("Network drives")) : segment.name)
                            .accessibilityAddTraits(segment.path == path ? .isSelected : [])
                            .id(segment.path)
                        }
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .frame(minWidth: geometry.size.width, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.leading)
                .task(id: path) { scroll.scrollTo(path, anchor: .trailing) }
            }
        }
        .frame(height: pathBarHeight)
        .background(.bar)
        .disabled(busy)
    }

    private func mediaSource(_ entry: NetworkEntry, drive: NetworkDrive) -> NetworkMediaSource? {
        guard let client = model.client else { return nil }
        return NetworkMediaSource(entry: entry, drive: drive, model: model, client: client)
    }
    private func perform(_ action: @escaping @MainActor () async -> Void) {
        operation?.cancel(); operation = Task { await action(); operation = nil }
    }
    private func call(_ op: String, _ values: [String: String] = [:]) async throws -> [String: HproseValue] {
        guard let client = model.client else { throw HouseholdError(L("Connect to your node first.")) }
        let identity = model.identity?.cacheIdentity
        let result = try await client.householdCall(op, values)
        try Task.checkCancellation()
        guard model.identity?.cacheIdentity == identity else { throw CancellationError() }
        return result
    }
    private func navigate(to destination: String, changingDrive: Bool = false) {
        if path != destination || changingDrive {
            path = destination
            entries = []; hasListing = false; error = ""
        }
        startRefresh()
    }
    private func startRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { await load() }
    }
    private func load() async {
        guard let scope = model.identity?.cacheIdentity, let client = model.client else { return }
        let token = UUID(), drive = selected, requestedPath = path
        refreshID = token
        refreshing = true; error = ""
        defer { if refreshID == token { refreshing = false } }
        func isCurrent() -> Bool {
            !Task.isCancelled && refreshID == token && model.identity?.cacheIdentity == scope &&
            selected?.id == drive?.id && path == requestedPath
        }
        let cache = NetworkListingCache.shared
        let generation = await cache.generation
        if !hasListing {
            if let drive {
                let cached = await cache.folder(scope: scope, drive: drive.id, path: requestedPath)
                guard isCurrent() else { return }
                if let cached { entries = cached; hasListing = true }
            } else {
                let cached = await cache.drives(scope: scope)
                guard isCurrent() else { return }
                if let cached { drives = cached; hasListing = true }
                canManage = model.identity?.household?.manager == true
            }
        }
        guard isCurrent() else { return }
        do {
            if let drive {
                let result = try await client.householdCall("network.browse", ["id": drive.id, "path": requestedPath])
                guard await cache.generation == generation, isCurrent() else { return }
                guard let rows = result["entries"]?.listValue else { throw HouseholdError(L("Cannot list this folder.")) }
                NetworkReadLimit.learn(result)
                let fresh = rows.map(NetworkEntry.init).filter { !$0.name.hasPrefix(".") }
                // Stable item identities and an unchanged container retain the scroll
                // position. An unchanged listing doesn't trigger a list update at all.
                if entries != fresh { entries = fresh }
                hasListing = true
                await cache.saveFolder(fresh, scope: scope, drive: drive.id, path: requestedPath, generation: generation)
            } else {
                let result = try await client.householdCall("network.list")
                guard await cache.generation == generation, isCurrent() else { return }
                guard let rows = result["drives"]?.listValue else { throw HouseholdError(L("The node refused this request.")) }
                NetworkReadLimit.learn(result)
                let fresh = rows.map(NetworkDrive.init)
                if drives != fresh { drives = fresh }
                canManage = result["can_manage"]?.boolValue ?? false
                hasListing = true
                await cache.saveDrives(fresh, scope: scope, generation: generation)
            }
        } catch is CancellationError {} catch {
            guard isCurrent() else { return }
            // The shared request policy already retried and checked the node.
            // Like the Files page, keep the cached listing and let the Offline row speak.
            if NodeConnection.connectionFailure(error) { return }
            let reason = error.localizedDescription
            if reason.contains("revoked") || reason.contains("not enrolled") {
                await cache.forget(scope: scope)
                guard isCurrent() else { return }
                entries = []; drives = []; hasListing = false
            } else if let drive, reason == "Network drive not found." {
                await cache.updateDrive(drive, to: nil, scope: scope)
                guard isCurrent() else { return }
                entries = []; hasListing = false
                onConnectionsChanged?(drive, nil)
            } else if let drive, ["This path is unavailable or is a symbolic link.",
                "Cannot open this file or folder on the share.", "Cannot open this share. Check its name and permissions."].contains(reason) {
                await cache.forgetFolder(scope: scope, drive: drive.id, path: requestedPath)
                guard isCurrent() else { return }
                entries = []; hasListing = false
            }
            self.error = L(reason)
        }
    }
    private func cleanTemporary() {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
    }
    private func download(_ entry: NetworkEntry, from drive: NetworkDrive) async {
        busy = true; error = ""; cleanTemporary()
        defer { busy = false; progress = "" }
        do {
            guard let source = mediaSource(entry, drive: drive) else { throw CancellationError() }
            defer { source.discardBufferedReads() }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("network-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            temporary = directory
            let url = directory.appendingPathComponent(entry.name)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw HouseholdError(L("Cannot create download file.")) }
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            var offset: Int64 = 0
            repeat {
                let count = max(1, min(Int64(NetworkReadLimit.value), entry.size - offset))
                let data = try await source.read(offset: offset, count: Int(count))
                try output.write(contentsOf: data); offset += Int64(data.count)
                progress = "\(entry.name) · \(Int(Double(offset) / Double(max(1, entry.size)) * 100))%"
            } while offset < entry.size
            try output.synchronize()
            preview = url
        } catch is CancellationError { cleanTemporary() }
        catch { cleanTemporary(); self.error = L(error.localizedDescription) }
    }
}

/// A linked location occupies the same slot as a regular file or folder, with
/// a drive icon so it is recognizable without an extra section above Files.
struct NetworkDriveItemLabel: View {
    let drive: NetworkDrive
    let grid: Bool
    var body: some View {
        if grid {
            VStack(spacing: 6) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 44)).foregroundStyle(.tint)
                    .frame(width: 104, height: 104)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                Text(drive.name).font(.caption).lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        } else {
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 24)).foregroundStyle(.tint).frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.name).lineLimit(1)
                    Text(drive.location).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }.contentShape(Rectangle())
        }
    }
}

/// Choose a private Files destination without modifying the network source.
private struct NetworkCopyPickerView: View {
    let target: NetworkShareTarget
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var destination = "/"
    @State private var name = ""

    var body: some View {
        Form {
            TextField(L("Name"), text: $name)
            Picker(L("Target folder"), selection: $destination) {
                ForEach(model.folderPaths, id: \.self) { path in
                    Text(path == "/" ? L("Drive root") : path).tag(path)
                }
            }
        }
        .navigationTitle(L("Copy to Files"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = target.entry.name }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L("Cancel")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                // The item lands in the chosen folder; "Copy" would repeat the command's name.
                Button(L("Paste")) {
                    model.startNetworkCopy(target, to: destination, named: name)
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
