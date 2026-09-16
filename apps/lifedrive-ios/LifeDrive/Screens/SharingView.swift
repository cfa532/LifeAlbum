import SwiftUI

/// The tallest link row on screen, which is what two rows of scroll height is
/// measured from.
private struct RowHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Everything that connects this drive to someone outside the household, in one
/// place: what they have sent in, and the links that let them.
///
/// The two halves used to be separate screens, and neither earns a destination
/// of its own -- an upload link is published rarely and a delivery arrives
/// rarely. They belong together because they are two ends of the same thing:
/// the link is what lets a file arrive, and the arrival is what the link was
/// for. What is waiting sits on top, because it is the half that needs a
/// decision.
struct SharingView: View {
    @EnvironmentObject private var model: AppModel

    @State private var composingUploadLink = false
    @State private var copied: String?
    @State private var choosingFolderFor: PendingDelivery?
    @State private var destination = "/"
    @State private var discarding: PendingDelivery?
    @State private var revoking: ShareRecord?
    @State private var rowHeight: CGFloat = 0

    var body: some View {
        List {
            waiting
            links
        }
        .navigationTitle("Sharing")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh(); await model.loadShares() }
        .task { await model.loadShares() }
        .sheet(isPresented: $composingUploadLink) {
            NavigationStack { ShareComposerView(object: nil, destination: nil) }
        }
        .confirmationDialog("Discard this file?",
                            isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                            titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                if let delivery = discarding { Task { await model.rejectDelivery(delivery) } }
                discarding = nil
            }
            Button("Cancel", role: .cancel) { discarding = nil }
        } message: {
            Text("It is deleted rather than moved to the trash.")
        }
        // A swipe was deliberate enough on its own; a button sitting on the row
        // is not, and revoking a link cannot be undone.
        .confirmationDialog("Revoke this link?",
                            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                            titleVisibility: .visible) {
            Button("Revoke", role: .destructive) {
                if let share = revoking { Task { await model.revokeShare(share) } }
                revoking = nil
            }
            Button("Cancel", role: .cancel) { revoking = nil }
        } message: {
            Text("Anyone holding it stops being able to use it.")
        }
        .sheet(item: $choosingFolderFor) { delivery in
            NavigationStack {
                Form {
                    Section {
                        Picker("Folder", selection: $destination) {
                            ForEach(model.folderPaths, id: \.self) { path in
                                Text(path == "/" ? "Drive root" : path).tag(path)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } footer: {
                        Text("The link that accepted this file no longer exists, so LifeDrive does not know where it was meant to go.")
                    }
                }
                .navigationTitle("Where should it go?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosingFolderFor = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Keep") {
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

    @ViewBuilder
    private var waiting: some View {
        if model.pending.isEmpty {
            Section {
                Text("Nothing to approve. Files sent over your request links wait here until you keep or discard them.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Needs your approval")
            }
        } else {
            Section {
                ForEach(model.pending) { delivery in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(delivery.displayName).font(.callout.weight(.medium)).lineLimit(2)
                        Text(caption(for: delivery)).font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Keep") {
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
                            Button("Discard", role: .destructive) { discarding = delivery }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Spacer()
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Needs your approval (\(model.pending.count))")
            } footer: {
                Text("Anyone with an upload link can send a file. Nothing reaches your drive until you keep it.")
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
                Label("Ask someone to send you files", systemImage: "tray.and.arrow.down")
            }
            linkList(model.shares.filter(\.isUploadLink))
        } header: {
            Text("Request links")
        } footer: {
            Text("A request link lets someone with no LifeDrive account send files into one folder. It always needs a password. What they send waits above until you keep it.")
        }

        Section("Links you shared") {
            linkList(model.shares.filter { !$0.isUploadLink })
            if !model.shares.contains(where: { !$0.isUploadLink }) {
                Text("No links yet. Hold a file or folder and choose Share.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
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
                            Text("Used up").font(.caption2).foregroundStyle(.orange)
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
                            Label(copied == share.token ? "Copied" : "Copy link", systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) { revoking = share } label: {
                            Label("Revoke", systemImage: "xmark.circle")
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
            ? "\(size) · the link that sent it is gone"
            : "\(size) · for \(delivery.destination)"
        guard let discardAt = delivery.discardAt else { return origin }
        return "\(origin) · discarded \(discardAt.formatted(date: .abbreviated, time: .omitted)) unless kept"
    }

    /// The record's path is a location, not a name: an upload link into the
    /// drive root is just "/". Say what the link is and where it leads.
    private func title(for share: ShareRecord) -> String {
        let name = share.path == "/" ? "Files" : (share.path as NSString).lastPathComponent
        // Listed under "Request links", so a request link only needs its folder.
        return share.isUploadLink ? "Into \(name)" : name
    }

    private func detail(for share: ShareRecord) -> String {
        let limit = share.isUploadLink
            ? "\(share.viewersUsed) of \(share.maxViewers) files"
            : "\(share.viewersUsed) of \(share.maxViewers) opens"
        return "\(limit) · expires \(share.expiresAt.prefix(10))\(share.passwordProtected ? " · password" : "")"
    }
}
