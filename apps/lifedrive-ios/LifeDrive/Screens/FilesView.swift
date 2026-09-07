import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Browsing, reading and writing the drive. One view serves every folder: a
/// subfolder pushes another copy of it, so there is no separate detail screen
/// and no second listing to keep in step.
struct FilesView: View {
    let parentPath: String
    let title: String

    @EnvironmentObject private var model: AppModel
    @State private var creatingFolder = false
    @State private var folderName = ""
    @State private var importing = false
    @State private var renaming: DriveObject?
    @State private var newName = ""
    @State private var sharing: DriveObject?
    @State private var previewing: URL?

    private var items: [DriveObject] { model.children(of: parentPath) }

    var body: some View {
        List {
            if !model.transfers.isEmpty {
                Section("Sending") {
                    ForEach(model.transfers.sorted(by: { $0.key < $1.key }), id: \.key) { name, fraction in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name).font(.footnote)
                            ProgressView(value: fraction)
                        }
                    }
                }
            }
            ForEach(items) { object in
                row(for: object)
            }
            if items.isEmpty && model.transfers.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "tray",
                                       description: Text("Add files with the button above."))
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .refreshable { await model.refresh() }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { importing = true } label: { Image(systemName: "arrow.up.doc") }
                Menu {
                    Button { creatingFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
                    NavigationLink { TrashView() } label: { Label("Trash", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("New folder", isPresented: $creatingFolder) {
            TextField("Name", text: $folderName)
            Button("Cancel", role: .cancel) { folderName = "" }
            Button("Create") {
                let name = folderName
                folderName = ""
                Task { await model.createFolder(named: name, in: parentPath) }
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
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
        .sheet(item: $sharing) { object in
            NavigationStack { ShareComposerView(object: object) }
        }
        .quickLookPreview($previewing)
    }

    @ViewBuilder
    private func row(for object: DriveObject) -> some View {
        Group {
            if object.isFolder {
                NavigationLink {
                    FilesView(parentPath: object.path, title: object.displayName)
                } label: {
                    label(for: object)
                }
            } else {
                Button {
                    Task { previewing = await model.localCopy(of: object) }
                } label: {
                    label(for: object)
                }
                .buttonStyle(.plain)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                Task { await model.trash(object) }
            } label: { Label("Delete", systemImage: "trash") }
            Button {
                renaming = object
                newName = object.displayName
            } label: { Label("Rename", systemImage: "pencil") }
                .tint(.orange)
            Button {
                sharing = object
            } label: { Label("Share", systemImage: "link") }
                .tint(.blue)
        }
    }

    private func label(for object: DriveObject) -> some View {
        HStack(spacing: 12) {
            FileCover(object: object)
            VStack(alignment: .leading, spacing: 2) {
                Text(object.displayName).lineLimit(1)
                if !object.isFolder {
                    Text(ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The picture of a file, or the icon standing in for one.
///
/// Loading happens in `.task`, so it belongs to the row: scroll a large folder
/// and the covers still off screen are cancelled rather than queued. Only the
/// kinds that can have a picture ask for one -- see ThumbnailStore, which is
/// careful about what fetching one costs.
struct FileCover: View {
    let object: DriveObject

    @EnvironmentObject private var model: AppModel
    @State private var cover: UIImage?

    private var canHaveCover: Bool { object.kind == "image" || object.kind == "video" }

    var body: some View {
        ZStack {
            if let cover {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                // A video reads as a video rather than as a still.
                if object.kind == "video" {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                }
            } else {
                Image(systemName: icon)
                    .foregroundStyle(object.isFolder ? Color.accentColor : .secondary)
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .task(id: object.contentID) {
            guard canHaveCover, cover == nil else { return }
            guard let url = await model.fileURL(for: object) else { return }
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
