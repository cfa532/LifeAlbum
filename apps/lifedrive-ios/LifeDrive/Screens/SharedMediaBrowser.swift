import SwiftUI
import QuickLook

struct SharedMediaBrowser: View {
    let share: SharedMediaClient
    @StateObject private var previews = NetworkPreviewStore()
    @StateObject private var documents = SharedDocumentFiles()
    @State private var entries: [NetworkEntry] = []
    @State private var sources: [String: NetworkMediaSource] = [:]
    @State private var path = "/"
    @State private var loading = false
    @State private var failure = ""
    @State private var grid = true
    @State private var media: MediaGallerySession?
    @State private var selection: String?
    @State private var document: URL?
    @State private var reload = 0
    private var sorted: [NetworkEntry] {
        entries.sorted { a, b in a.folder != b.folder ? a.folder : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if share.folder {
                    Button(L("Back"), systemImage: "chevron.left") {
                        path = (path as NSString).deletingLastPathComponent
                        if path.isEmpty { path = "/" }
                    }.disabled(path == "/" || loading)
                }
                Text(path == "/" ? share.name : (path as NSString).lastPathComponent).lineLimit(1)
                Spacer()
                Button { grid.toggle() } label: { Image(systemName: grid ? "list.bullet" : "square.grid.2x2") }
                    .accessibilityLabel(L(grid ? "List view" : "Grid view"))
                Button { reload += 1 } label: { Image(systemName: "arrow.clockwise") }.disabled(loading)
            }.padding()
            if loading { ProgressView().padding() }
            if !failure.isEmpty { Text(failure).foregroundStyle(.red).padding() }
            ScrollView {
                LazyVGrid(columns: grid ? [GridItem(.adaptive(minimum: 110))] : [GridItem(.flexible())], spacing: 16) {
                    ForEach(sorted) { entry in
                        Button { open(entry) } label: {
                            if grid {
                                VStack {
                                    cover(entry, size: 100)
                                    Text(entry.name).font(.caption).lineLimit(2)
                                }.frame(maxWidth: .infinity)
                            } else {
                                HStack(spacing: 12) {
                                    cover(entry, size: 40)
                                    VStack(alignment: .leading) {
                                        Text(entry.name).lineLimit(1)
                                        if !entry.folder { Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                }.frame(maxWidth: .infinity)
                            }
                        }.buttonStyle(.plain)
                    }
                }.padding()
            }
        }
        .task(id: path + String(reload)) { await load() }
        .fullScreenCover(item: $media) { session in
            MediaGalleryScreen(session: session, selectionID: $selection, actions: { _ in [] })
        }
        .quickLookPreview($document)
    }
    @ViewBuilder private func cover(_ entry: NetworkEntry, size: CGFloat) -> some View {
        if let source = sources[entry.path] { NetworkEntryThumbnail(source: source, store: previews, size: size) }
        else { Image(systemName: entry.symbol).font(.system(size: size / 2)).frame(width: size, height: size) }
    }
    @MainActor private func load() async {
        loading = true; failure = ""
        defer { loading = false }
        do {
            let listed: [NetworkEntry]
            if share.folder { listed = try await share.browse(path) } else { listed = [try await share.single()] }
            try Task.checkCancellation()
            previews.clear()
            entries = listed
            sources = Dictionary(uniqueKeysWithValues: listed.filter { !$0.folder }.map { ($0.path, NetworkMediaSource(entry: $0, share: share)) })
        } catch is CancellationError {} catch { failure = SharedFileView.message(for: (error as? LifeDriveError)?.code ?? "", fallback: error.localizedDescription) }
    }
    private func open(_ entry: NetworkEntry) {
        if entry.folder { path = entry.path; return }
        if entry.isImage || entry.isVideo || entry.isAudio, let initial = sources[entry.path] {
            media = MediaGallerySession(initial: initial, items: sorted.filter { $0.isImage || $0.isVideo || $0.isAudio }.compactMap { sources[$0.path] }, previews: previews)
        } else {
            Task {
                do {
                    guard let source = sources[entry.path], entry.size <= 128 * 1024 * 1024 else { throw HouseholdError(L("This file is too large to preview.")) }
                    let directory = documents.directory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let file = directory.appendingPathComponent(entry.name)
                    FileManager.default.createFile(atPath: file.path, contents: nil)
                    let output = try FileHandle(forWritingTo: file)
                    defer { try? output.close() }
                    var offset: Int64 = 0
                    while offset < entry.size {
                        let data = try await source.read(offset: offset, count: 1024 * 1024)
                        try output.write(contentsOf: data); offset += Int64(data.count)
                    }
                    document = file
                } catch { failure = error.localizedDescription }
            }
        }
    }
}

private final class SharedDocumentFiles: ObservableObject {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shared-documents-" + UUID().uuidString)
    deinit { try? FileManager.default.removeItem(at: directory) }
}
