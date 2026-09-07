import AVKit
import PhotosUI
import QuickLook
import SwiftUI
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

    @EnvironmentObject private var model: AppModel
    @AppStorage("lifedrive.files.grid") private var gridView = true

    @State private var creatingFolder = false
    @State private var folderName = ""
    @State private var importing = false
    @State private var picking: [PhotosPickerItem] = []
    @State private var renaming: DriveObject?
    @State private var newName = ""
    @State private var sharing: DriveObject?
    @State private var requestingInto: String?
    @State private var relocating: (object: DriveObject, copy: Bool)?
    @State private var previewing: URL?
    @State private var playing: VideoStream?

    private var items: [DriveObject] { model.children(of: parentPath) }

    var body: some View {
        presenting(
            listing
                .navigationTitle(title)
                // The same compact heading in every folder. A large title at
                // the root is a second layout for the same screen: the header
                // reflows on the way in and again on the way out, moving the
                // first row about fifty points under a toolbar that stays put.
                .navigationBarTitleDisplayMode(.inline)
                .refreshable { await model.refresh() }
                .toolbar { toolbar }
        )
    }

    @ViewBuilder
    private var listing: some View {
        if items.isEmpty && model.transfers.isEmpty {
            ContentUnavailableView("Nothing here yet", systemImage: "tray",
                                   description: Text("Add files with the button above."))
        } else if gridView {
            grid
        } else {
            list
        }
    }

    /// Every dialog, importer and cover this screen can raise. Split off the
    /// main chain because the type-checker gives up on one long enough to hold
    /// all of them.
    private func presenting<Base: View>(_ base: Base) -> some View {
        base
            .alert("New folder", isPresented: $creatingFolder) {
                TextField("Name", text: $folderName)
                Button("Cancel", role: .cancel) { folderName = "" }
                Button("Create") {
                    let name = folderName
                    folderName = ""
                    Task { await model.createFolder(named: name, in: parentPath) }
                }
            }
            .alert("Rename", isPresented: renamingActive) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Rename") {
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
            .sheet(item: requestDestination) { destination in
                NavigationStack { ShareComposerView(object: nil, destination: destination.path) }
            }
            .sheet(item: relocation) { move in
                NavigationStack { FolderPickerView(move: move) }
            }
            .quickLookPreview($previewing)
            // Video gets a player rather than a preview, so it streams instead
            // of being downloaded whole first.
            .fullScreenCover(item: $playing) { stream in
                VideoPlayerScreen(stream: stream)
            }
    }

    private var renamingActive: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var requestDestination: Binding<Destination?> {
        Binding(get: { requestingInto.map(Destination.init) }, set: { requestingInto = $0?.path })
    }

    private var relocation: Binding<Relocation?> {
        Binding(get: { relocating.map { Relocation(object: $0.object, copy: $0.copy) } },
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
                model.message = "Those items could not be read from your photo library."
                return
            }
            await model.upload(urls, into: parentPath)
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: - The two menus at the top

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            // Two separate buttons rather than one Add menu. Photos and files
            // come from different pickers on a phone, and putting a picture on
            // the drive is the common case -- it should not be two taps behind
            // a menu.
            PhotosPicker(selection: $picking, matching: .any(of: [.images, .videos])) {
                Image(systemName: "photo.badge.plus")
            }
            Button { importing = true } label: { Image(systemName: "doc.badge.plus") }

            Menu {
                Button { creatingFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
                Divider()
                Picker("Sort", selection: $model.sortOrder) {
                    ForEach(AppModel.SortOrder.allCases) { Text($0.rawValue).tag($0) }
                }
                Button {
                    gridView.toggle()
                } label: {
                    Label(gridView ? "List view" : "Grid view",
                          systemImage: gridView ? "list.bullet" : "square.grid.2x2")
                }
                if isRoot {
                    // Drive-wide rather than folder-wide, and all of it rare:
                    // asking for files, seeing what arrived, and signing a
                    // browser in happen a handful of times in the life of an
                    // install. Hence down here, and hence one entry for the two
                    // halves of the same thing -- see SharingView.
                    Divider()
                    NavigationLink { SharingView() } label: {
                        Label(model.pending.isEmpty ? "Sharing" : "Sharing (\(model.pending.count) waiting)",
                              systemImage: "person.2")
                    }
                    NavigationLink { TrashView() } label: { Label("Trash", systemImage: "trash") }
                    Divider()
                    NavigationLink { ScanView() } label: { Label("Sign a browser in", systemImage: "qrcode.viewfinder") }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .overlay(alignment: .topTrailing) {
                        if isRoot && !model.pending.isEmpty {
                            Circle().fill(.red).frame(width: 8, height: 8).offset(x: 3, y: -2)
                        }
                    }
            }
        }
    }

    // MARK: - The two ways to show a folder

    private var grid: some View {
        ScrollView {
            transfers
            // Aligned to the top of the row, not centred in it. A card is as
            // tall as its name needs -- one line for a folder, two for a long
            // filename, plus a size line that a folder does not have -- and the
            // default centres each one in the row, so covers of different cards
            // start at different heights. Visible all along in the covers
            // themselves; obvious once a checkbox sat on each.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 14, alignment: .top)], spacing: 16) {
                ForEach(items) { object in
                    card(for: object)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private var list: some View {
        List {
            if !model.transfers.isEmpty {
                Section("Sending") { transferRows }
            }
            ForEach(items) { object in
                row(for: object)
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private var transfers: some View {
        if !model.transfers.isEmpty {
            VStack(alignment: .leading, spacing: 8) { transferRows }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
    }

    private var transferRows: some View {
        ForEach(model.transfers.sorted(by: { $0.key < $1.key }), id: \.key) { name, fraction in
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.footnote).lineLimit(1)
                ProgressView(value: fraction)
            }
        }
    }

    @ViewBuilder
    private func card(for object: DriveObject) -> some View {
        // A folder pushes; a file previews. Two different things, so two
        // different controls -- collapsing both into one button is what stopped
        // folders opening at all.
        if object.isFolder {
            NavigationLink {
                FilesView(parentPath: object.path, title: object.displayName)
            } label: {
                cardLabel(for: object)
            }
            .buttonStyle(.plain)
            .contextMenu { actions(for: object) }
        } else {
            Button { open(object) } label: { cardLabel(for: object) }
                .buttonStyle(.plain)
                .contextMenu { actions(for: object) }
        }
    }

    private func cardLabel(for object: DriveObject) -> some View {
        VStack(spacing: 6) {
                FileCover(object: object, size: 104)
                Text(object.displayName)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            if !object.isFolder {
                Text(ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func row(for object: DriveObject) -> some View {
        if object.isFolder {
            NavigationLink {
                FilesView(parentPath: object.path, title: object.displayName)
            } label: {
                rowLabel(for: object)
            }
            .contextMenu { actions(for: object) }
            .swipeActions(edge: .trailing) { rowSwipeActions(for: object) }
        } else {
            Button { open(object) } label: { rowLabel(for: object) }
                .buttonStyle(.plain)
                .contextMenu { actions(for: object) }
                .swipeActions(edge: .trailing) { rowSwipeActions(for: object) }
        }
    }

    private func rowLabel(for object: DriveObject) -> some View {
        HStack(spacing: 12) {
                FileCover(object: object, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(object.displayName).lineLimit(1)
                    if !object.isFolder {
                        Text(ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func rowSwipeActions(for object: DriveObject) -> some View {
        Button(role: .destructive) { Task { await model.trash(object) } } label: {
            Label("Delete", systemImage: "trash")
        }
        Button { sharing = object } label: { Label("Share", systemImage: "link") }.tint(.blue)
    }

    /// Everything you can do to one item, in the order the web client's item
    /// menu uses.
    @ViewBuilder
    private func actions(for object: DriveObject) -> some View {
        if object.isFolder {
            NavigationLink { FilesView(parentPath: object.path, title: object.displayName) } label: {
                Label("Open", systemImage: "folder")
            }
        } else {
            Button { open(object) } label: { Label("Preview", systemImage: "eye") }
        }
        Button { sharing = object } label: { Label("Share", systemImage: "link") }
        if object.isFolder {
            Button { requestingInto = object.path } label: {
                Label("Request files here", systemImage: "tray.and.arrow.down")
            }
        }
        Button { renaming = object; newName = object.displayName } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button { relocating = (object, false) } label: { Label("Move", systemImage: "folder") }
        Button { relocating = (object, true) } label: { Label("Copy", systemImage: "doc.on.doc") }
        Divider()
        Button(role: .destructive) { Task { await model.trash(object) } } label: {
            Label("Move to Trash", systemImage: "trash")
        }
    }

    private func open(_ object: DriveObject) {
        Task {
            if object.kind == "video" {
                playing = await model.videoStream(for: object)
            } else {
                previewing = await model.localCopy(of: object)
            }
        }
    }
}

private struct VideoPlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    // Held, not built in body. Constructing the player inside body made a new
    // one on every re-render, which is why playback would not have survived one.
    @State private var player: AVPlayer
    // The stream owns the resource loader that feeds the player and writes the
    // bytes to the cache. Letting it go would stall playback mid-frame.
    private let stream: VideoStream

    init(stream: VideoStream) {
        self.stream = stream
        _player = State(initialValue: AVPlayer(playerItem: AVPlayerItem(asset: stream.asset)))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: player)
                .ignoresSafeArea()
            Button {
                player.pause()
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.9), .black.opacity(0.35))
            }
            .padding(20)
        }
        .onAppear {
            // Playback, so a film is not silenced by the ring switch the way a
            // notification sound should be.
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
        }
        .onDisappear { player.pause() }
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
    let object: DriveObject
    let copy: Bool
    var id: String { "\(copy)-\(object.path)" }
}

/// Where a move or a copy should land. Every folder in the drive, flat, because
/// a phone has no room for a tree and the paths already read as one.
struct FolderPickerView: View {
    let move: Relocation

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var destination = "/"

    var body: some View {
        Form {
            Section {
                Picker("Folder", selection: $destination) {
                    ForEach(model.folderPaths, id: \.self) { path in
                        Text(path == "/" ? "Drive root" : path).tag(path)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("\(move.copy ? "Copy" : "Move") \(move.object.displayName) to")
            }
        }
        .navigationTitle(move.copy ? "Copy" : "Move")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(move.copy ? "Copy" : "Move") {
                    let target = destination
                    let object = move.object
                    let copying = move.copy
                    Task {
                        if copying { await model.copy(object, to: target) }
                        else { await model.move(object, to: target) }
                    }
                    dismiss()
                }
                .disabled(destination == move.object.parentPath && !move.copy)
            }
        }
    }
}

struct TrashView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            ForEach(model.trashed) { object in
                HStack {
                    Text(object.displayName)
                    Spacer()
                    Text(object.originalPath ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { Task { await model.purge(object) } } label: {
                        Label("Delete for good", systemImage: "trash.slash")
                    }
                    Button { Task { await model.restore(object) } } label: {
                        Label("Restore", systemImage: "arrow.uturn.backward")
                    }.tint(.green)
                }
            }
            if model.trashed.isEmpty {
                ContentUnavailableView("Trash is empty", systemImage: "trash")
            }
        }
        .navigationTitle("Trash")
        .refreshable { await model.refresh() }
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
    @State private var cover: UIImage?

    private var canHaveCover: Bool { object.kind == "image" || object.kind == "video" }

    var body: some View {
        ZStack {
            if let cover {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                if object.kind == "video" {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: size * 0.28))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                }
            } else {
                if size > 60 { Color.secondary.opacity(0.08) }
                Image(systemName: icon)
                    .font(.system(size: size > 60 ? size * 0.34 : 17))
                    .foregroundStyle(object.isFolder ? Color.accentColor : .secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 60 ? 12 : 7))
        .task(id: object.contentID) {
            guard canHaveCover, cover == nil else { return }
            guard let url = await model.coverURL(for: object) else { return }
            cover = await ThumbnailStore.shared.thumbnail(for: object, at: url)
        }
    }

    private var icon: String {
        switch object.kind {
        case "folder": return "folder.fill"
        case "image": return "photo"
        case "video": return "film"
        case "audio": return "waveform"
        case "pdf": return "doc.richtext"
        default: return "doc"
        }
    }
}
