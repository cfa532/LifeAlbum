import SwiftUI
import QuickLook

struct NetworkDrive: Identifiable, Hashable {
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
struct NetworkEntry: Identifiable, Sendable {
    let name: String
    let path: String
    let folder: Bool
    let size: Int64
    let version: String
    var id: String { path }
    init(_ row: HproseValue) {
        name = row["name"]?.stringValue ?? ""
        path = row["path"]?.stringValue ?? ""
        folder = row["folder"]?.boolValue ?? false
        size = Int64(row["size"]?.intValue ?? 0)
        version = row["version"]?.stringValue ?? ""
    }
}

/// A node-owned connection, shared by this person's paired native and web clients.
struct NetworkDrivesView: View {
    var initialDriveID: String? = nil
    var onConnectionsChanged: ((NetworkDrive, NetworkDrive?) -> Void)? = nil
    @StateObject private var connectionActions = NetworkConnectionActions()
    @EnvironmentObject private var model: AppModel
    @State private var drives: [NetworkDrive] = []
    @State private var entries: [NetworkEntry] = []
    @State private var selected: NetworkDrive?
    @State private var path = "/"
    @State private var canManage = false
    @State private var busy = false
    @State private var error = ""
    @State private var progress = ""
    @State private var media: NetworkMediaSource?
    @StateObject private var previews = NetworkPreviewStore()
    @State private var preview: URL?
    @State private var temporary: URL?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                Text(L("SMB / Windows shares · Read only. Your node must be able to reach the server."))
                    .font(.footnote).foregroundStyle(.secondary)
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if busy { ProgressView(progress.isEmpty ? L("Connecting…") : progress) }
            }
            if let selected {
                Section {
                    Button(L("Back")) {
                        if path == "/" { self.selected = nil } else { path = (path as NSString).deletingLastPathComponent }
                        perform { await load() }
                    }
                    if path != "/" { Text(path).font(.caption).foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        Button {
                            if entry.folder { path = entry.path; perform { await load() } }
                            else if entry.isImage || entry.isVideo || entry.isAudio {
                                media = mediaSource(entry, drive: selected)
                            } else { perform { await download(entry, from: selected) } }
                        } label: {
                            HStack(spacing: 12) {
                                if let source = mediaSource(entry, drive: selected) { NetworkEntryThumbnail(source: source, store: previews) }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.name).lineLimit(2)
                                    if !entry.folder { Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .contextMenu {
                            if !entry.folder {
                                Button(L("Download"), systemImage: "arrow.down.doc") {
                                    perform { await download(entry, from: selected) }
                                }
                            }
                        }
                    }
                    if entries.isEmpty && !busy && error.isEmpty { Text(L("Nothing here yet")) }
                }
            } else {
                Section(L("Network drives")) {
                    ForEach(drives) { drive in
                        Button { selected = drive; path = "/"; perform { await load() } } label: {
                            Label { VStack(alignment: .leading) { Text(drive.name); Text(drive.location).font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: "externaldrive.connected.to.line.below") }
                        }
                        .contextMenu {
                            if canManage {
                                Button(L("Rename"), systemImage: "pencil") { connectionActions.rename(drive) }
                                Button(L("Delete Connection"), systemImage: "trash", role: .destructive) { connectionActions.remove(drive) }
                            }
                        }
                        .swipeActions { if canManage { Button(L("Delete Connection"), role: .destructive) { connectionActions.remove(drive) } } }
                    }
                    if drives.isEmpty && !busy && error.isEmpty { Text(L("No network drives linked yet.")) }
                }
            }
        }
        .disabled(busy)
        .modifier(NetworkConnectionDialogs(actions: connectionActions) { original, updated in
            if let index = drives.firstIndex(where: { $0.id == original.id }) {
                if let updated { drives[index] = updated } else { drives.remove(at: index) }
            }
            if selected?.id == original.id { selected = updated }
            onConnectionsChanged?(original, updated)
        })
        .navigationTitle(selected?.name ?? L("Network drives"))
        .toolbar {
            if busy && operation != nil {
                Button(L("Cancel")) { operation?.cancel() }
            } else {
                Button(L("Refresh"), systemImage: "arrow.clockwise") { perform { await load() } }.disabled(busy)
            }
        }
        .task {
            await load()
            if let initialDriveID, let drive = drives.first(where: { $0.id == initialDriveID }) {
                selected = drive
                await load()
            }
        }
        .onDisappear {
            operation?.cancel()
            if preview == nil { cleanTemporary() }
        }
        .onChange(of: model.identity?.cacheIdentity) { _, _ in
            operation?.cancel(); drives = []; entries = []; selected = nil; canManage = false; preview = nil; media = nil; previews.clear(); cleanTemporary()
        }
        .fullScreenCover(item: $media) { source in NetworkMediaViewer(source: source, store: previews) }
        .quickLookPreview($preview)
        .onChange(of: preview) { _, value in if value == nil { cleanTemporary() } }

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
    private func load() async {
        busy = true; error = ""; entries = []
        defer { busy = false }
        do {
            if let selected {
                let result = try await call("network.browse", ["id": selected.id, "path": path])
                entries = (result["entries"]?.listValue ?? []).map(NetworkEntry.init).filter { !$0.name.hasPrefix(".") }
            } else {
                let result = try await call("network.list")
                drives = (result["drives"]?.listValue ?? []).map(NetworkDrive.init)
                canManage = result["can_manage"]?.boolValue ?? false
            }
        } catch is CancellationError {} catch { self.error = L(error.localizedDescription) }
    }
    private func cleanTemporary() {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
    }
    private func download(_ entry: NetworkEntry, from drive: NetworkDrive) async {
        busy = true; error = ""; cleanTemporary()
        defer { busy = false; progress = "" }
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("network-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            temporary = directory
            let url = directory.appendingPathComponent(entry.name)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw HouseholdError(L("Cannot create download file.")) }
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            var offset: Int64 = 0
            repeat {
                let count = max(1, min(524288, entry.size - offset))
                let result = try await call("network.read", ["id": drive.id, "path": entry.path, "version": entry.version, "offset": String(offset), "count": String(count)])
                guard let encoded = result["data"]?.stringValue, let data = Data(base64Encoded: encoded),
                      Int64(result["size"]?.intValue ?? -1) == entry.size, data.count <= count,
                      !data.isEmpty || offset == entry.size else { throw HouseholdError(L("The file changed. Refresh the folder and download again.")) }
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
