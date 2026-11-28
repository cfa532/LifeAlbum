import SwiftUI

/// The tallest link row on screen, which is what two rows of scroll height is
/// measured from.
private struct RowHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Links, incoming files and download activity share one main navigation tab.
struct SharingView: View {
    @EnvironmentObject private var model: AppModel

    @State private var composingUploadLink = false
    @State private var copied: String?
    @State private var choosingFolderFor: PendingDelivery?
    @State private var destination = "/"
    @State private var discarding: PendingDelivery?
    @State private var revoking: ShareRecord?
    @State private var rowHeight: CGFloat = 0
    /// The first load of the links, shown for at most six seconds.
    @State private var loadingLinks = false

    var body: some View {
        List {
            if model.identity == nil {
                Button(L("Connect to your node first.")) { model.pairing = true }
            } else {
                if !model.fileCopies.isEmpty {
                    Section(L("Copy to Files")) {
                        ForEach(model.fileCopies) { copy in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(copy.name).lineLimit(2)
                                Text(L("Copying {0} to {1}…", copy.fileName, copy.destinationLabel)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                if copy.total > 0 {
                                    ProgressView(value: Double(copy.bytes), total: Double(copy.total))
                                    Text(ByteCountFormatter.string(fromByteCount: copy.bytes, countStyle: .file) + " / " + ByteCountFormatter.string(fromByteCount: copy.total, countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                NetworkDownloadsSection()
                waiting
                links
            }
        }
        .nodeOfflineBar()
        // The links load at once, as on Android. Files waiting for approval come
        // with the Files refresh, which lists the whole drive; the links used to
        // wait for that listing, which on a busy node took minutes.
        .refreshableWhileVisible {
            Task { await model.refresh() }
            await model.loadShares()
        }
        // Keyed to the identity, as Android is: at launch this screen can appear before
        // the pairing is restored, when there is no client yet and the load returns.
        .task(id: model.identity?.cacheIdentity) {
            guard !model.sharesCheckedRecently else { return }
            loadingLinks = true
            // A slow node keeps loading past six seconds, but the spinner goes.
            let cap = Task { try await Task.sleep(for: .seconds(6)); loadingLinks = false }
            await model.loadShares(automatically: true)
            cap.cancel()
            // A newer identity's load owns the spinner now.
            if !Task.isCancelled { loadingLinks = false }
        }
        .sheet(isPresented: $composingUploadLink) {
            NavigationStack { ShareComposerView(object: nil, destination: nil) }
        }
        .confirmationDialog(L("Discard this file?"),
                            isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                            titleVisibility: .visible, presenting: discarding) { delivery in
            Button(L("Discard"), role: .destructive) {
                Task { await model.rejectDelivery(delivery) }
                discarding = nil
            }
            Button(L("Cancel"), role: .cancel) { discarding = nil }
        } message: { _ in
            Text(L("It is deleted rather than moved to the trash."))
        }
        // A swipe was deliberate enough on its own; a button sitting on the row
        // is not, and revoking a link cannot be undone.
        .confirmationDialog(L("Revoke this link?"),
                            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                            titleVisibility: .visible, presenting: revoking) { share in
            Button(L("Revoke"), role: .destructive) {
                // Use the presented value: dismissal can clear revoking first.
                Task { await model.revokeShare(share) }
                revoking = nil
            }
            Button(L("Cancel"), role: .cancel) { revoking = nil }
        } message: { _ in
            Text(L("Anyone holding it stops being able to use it."))
        }
        .sheet(item: $choosingFolderFor) { delivery in
            NavigationStack {
                Form {
                    Section {
                        Picker(L("Folder"), selection: $destination) {
                            ForEach(model.folderPaths, id: \.self) { path in
                                Text(path == "/" ? L("Drive root") : path).tag(path)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: {
                        SettingsInfoHeader(title: L("Folder"), message: L("Choose the folder where this incoming file will be saved when you keep it. A folder is needed because its original request link no longer exists."))
                    }
                }
                .navigationTitle(L("Where should it go?"))
                .navigationBarTitleDisplayMode(.inline)
                .nodeOfflineBar()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { choosingFolderFor = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("Keep")) {
                            let target = destination
                            Task { await model.acceptDelivery(delivery, destination: target) }
                            choosingFolderFor = nil
                        }
                    }
                }
            }
        }
    }

    // MARK: - What arrived

    /// Only shown while something waits: an empty approval section was a
    /// permanent paragraph above the links for something that rarely happens.
    @ViewBuilder
    private var waiting: some View {
        if !model.pending.isEmpty {
            Section {
                if model.pending.count > 1 {
                    Button(L("Approve all")) { Task { await model.acceptAllDeliveries() } }
                        .disabled(model.busy)
                }
                ForEach(model.pending) { delivery in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(delivery.displayName).font(.callout.weight(.medium)).lineLimit(2)
                        Text(caption(for: delivery)).font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button(L("Keep")) {
                                if delivery.destination.isEmpty {
                                    // The link that admitted it is gone, so
                                    // nothing records where it should go.
                                    choosingFolderFor = delivery
                                    destination = "/"
                                } else {
                                    Task { await model.acceptDelivery(delivery) }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Button(L("Discard"), role: .destructive) { discarding = delivery }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Spacer()
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                SettingsInfoHeader(title: L("Needs your approval ({0})", model.pending.count), message: L("Anyone with an upload link can send a file. Nothing reaches your drive until you keep it."))
            }
        }
    }

    // MARK: - What lets them

    @ViewBuilder
    private var links: some View {
        // Request links are ways for others to send files in, so they sit with
        // the button that makes them, not among the links to your files.
        Section {
            Button {
                composingUploadLink = true
            } label: {
                Label(L("Ask someone to send you files"), systemImage: "tray.and.arrow.down")
            }
            linkList(model.shares.filter(\.isUploadLink))
        } header: {
            SettingsInfoHeader(title: L("Request links"), message: L("Let anyone upload files to a folder using a link. Files are saved only after you approve them."))
        }

        Section {
            linkList(model.shares.filter { !$0.isUploadLink })
            if !model.shares.contains(where: { !$0.isUploadLink }) {
                if loadingLinks {
                    ProgressView().frame(maxWidth: .infinity).accessibilityLabel(L("Loading"))
                } else {
                    Text(L("No links yet"))
                }
            }
        } header: {
            Text(L("Links you shared"))
        }
    }

    /// A household that publishes links steadily ends up with a list that
    /// pushes everything else off this screen. Show two of them and scroll the
    /// rest in place, with the indicator visible so it is clear there are more.
    ///
    /// The height is two of the tallest measured row rather than a constant:
    /// the rows carry a URL and a date that wrap differently at larger Dynamic
    /// Type sizes, and a constant would cut the second row in half there.
    @ViewBuilder
    private func linkList(_ shares: [ShareRecord]) -> some View {
        let scrolls = shares.count > 2 && rowHeight > 0
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(shares.enumerated()), id: \.element.id) { index, share in
                    if index > 0 { Divider() }
                    shareRow(share)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: RowHeightKey.self, value: proxy.size.height)
                        })
                }
            }
        }
        .onPreferenceChange(RowHeightKey.self) { rowHeight = $0 }
        .frame(maxHeight: scrolls ? rowHeight * 2 : nil)
        .scrollDisabled(!scrolls)
        .scrollIndicators(scrolls ? .visible : .hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
    }

    private func shareRow(_ share: ShareRecord) -> some View {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: share.isUploadLink ? "tray.and.arrow.down" : "link")
                        Text(title(for: share)).font(.callout.weight(.medium)).lineLimit(1)
                        Spacer()
                        if share.exhausted {
                            Text(L("Used up")).font(.caption2).foregroundStyle(.orange)
                        }
                    }
                    if let nodeID = model.identity?.nodeID {
                        // The link itself, as Copy link puts it on the pasteboard.
                        Text(SharedFileLink.shareURL(token: share.token, nodeID: nodeID).absoluteString)
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Text(detail(for: share)).font(.caption).foregroundStyle(.secondary)
                    // Revoke was a swipe action, which only a List row gets.
                    // Inside the scroll container the swipe is gone, so the one
                    // way to take a link back has to be on the row itself.
                    HStack {
                        Button {
                            Task {
                                UIPasteboard.general.string = await model.shareLink(for: share)
                                copied = share.token
                            }
                        } label: {
                            Label(copied == share.token ? L("Copied") : L("Copy link"), systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) { revoking = share } label: {
                            Label(L("Revoke"), systemImage: "xmark.circle")
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 8)
    }

    private func caption(for delivery: PendingDelivery) -> String {
        let size = ByteCountFormatter.string(fromByteCount: delivery.size, countStyle: .file)
        let origin = delivery.destination.isEmpty
            ? L("{0} · the link that sent it is gone", size)
            : L("{0} · for {1}", size, delivery.destination)
        guard let discardAt = delivery.discardAt else { return origin }
        return L("{0} · discarded {1} unless kept", origin, discardAt.formatted(date: .abbreviated, time: .omitted))
    }

    /// The record's path is a location, not a name: an upload link into the
    /// drive root is just "/". Say what the link is and where it leads.
    private func title(for share: ShareRecord) -> String {
        let name = share.path == "/" ? L("Files") : (share.path as NSString).lastPathComponent
        // Listed under "Request links", so a request link only needs its folder.
        return share.isUploadLink ? L("Into {0}", name) : name
    }

    private func detail(for share: ShareRecord) -> String {
        let limit = share.isUploadLink
            ? L("{0} of {1} files", share.viewersUsed, share.maxViewers)
            : share.maxViewers > 0 ? L("{0} of {1} opens", share.viewersUsed, share.maxViewers) : L("Unlimited opens")
        // A file or folder share may never expire (an empty expires_at).
        let terms = share.expiresAt.isEmpty
            ? [limit, L("Never expires")].joined(separator: " · ") + (share.passwordProtected ? L(" · password") : "")
            : L("{0} · expires {1}{2}", limit, share.expiresAt.prefix(10), share.passwordProtected ? L(" · password") : "")
        return terms
            + (share.autoApprove ? " " + L("· approves automatically") : "")
    }
}
