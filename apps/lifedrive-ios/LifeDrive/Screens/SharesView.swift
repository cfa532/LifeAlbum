import SwiftUI

/// Published links and upload links. The node keeps both in one registry, and
/// so does this screen -- they differ in what they do, not in how they are
/// managed: both expire, both can be revoked, and revoking is what actually
/// takes a link away.
struct SharesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var composingUploadLink = false
    @State private var copied: String?

    var body: some View {
        List {
            Section {
                Button {
                    composingUploadLink = true
                } label: {
                    Label("Ask someone to send you files", systemImage: "tray.and.arrow.down")
                }
            } footer: {
                Text("An upload link lets someone with no LifeDrive account put files in one folder. It always needs a password, because it is a way in.")
            }

            ForEach(model.shares) { share in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: share.isUploadLink ? "tray.and.arrow.down" : "link")
                        Text(share.path).font(.callout.weight(.medium)).lineLimit(1)
                        Spacer()
                        if share.exhausted {
                            Text("Used up").font(.caption2).foregroundStyle(.orange)
                        }
                    }
                    Text(detail(for: share))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button {
                            Task {
                                let link = await model.shareLink(for: share)
                                UIPasteboard.general.string = link
                                copied = share.token
                            }
                        } label: {
                            Label(copied == share.token ? "Copied" : "Copy link", systemImage: "doc.on.doc")
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        Spacer()
                    }
                }
                .padding(.vertical, 2)
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        Task { await model.revokeShare(share) }
                    } label: { Label("Revoke", systemImage: "xmark.circle") }
                }
            }

            if model.shares.isEmpty {
                ContentUnavailableView("No links yet", systemImage: "link",
                                       description: Text("Swipe a file in Files to share it."))
            }
        }
        .navigationTitle("Sharing")
        .refreshable { await model.loadShares() }
        .task { await model.loadShares() }
        .sheet(isPresented: $composingUploadLink) {
            NavigationStack { ShareComposerView(object: nil, destination: nil) }
        }
    }

    private func detail(for share: ShareRecord) -> String {
        let limit = share.isUploadLink
            ? "\(share.viewersUsed) of \(share.maxViewers) files"
            : "\(share.viewersUsed) of \(share.maxViewers) opens"
        let expiry = share.expiresAt.prefix(10)
        return "\(limit) · expires \(expiry)\(share.passwordProtected ? " · password" : "")"
    }
}

/// Publishing one link. `object` nil means an upload link, which names a
/// destination folder rather than something to publish.
struct ShareComposerView: View {
    let object: DriveObject?
    /// The folder an upload link should fill. Passed in, because the request
    /// starts from a folder -- "Request files here" -- rather than from a
    /// picker the person has to find the folder in again.
    var destination: String?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var days = 7
    @State private var maxUses = 20
    @State private var password = ""
    @State private var chosenDestination = "/"
    @State private var sizeLimitMB = 512

    private var isUploadLink: Bool { object == nil }

    var body: some View {
        Form {
            if let object {
                Section("Sharing") {
                    Text(object.path).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section("Files land in") {
                    Picker("Folder", selection: $chosenDestination) {
                        ForEach(model.folderPaths, id: \.self) { path in
                            Text(path == "/" ? "Drive root" : path).tag(path)
                        }
                    }
                }
                Section("Largest single file") {
                    Stepper("\(sizeLimitMB) MB", value: $sizeLimitMB, in: 1...2048, step: 64)
                }
            }

            Section("Expires in") {
                Stepper("\(days) day\(days == 1 ? "" : "s")", value: $days, in: 1...90)
            }
            Section(isUploadLink ? "Files it will accept" : "Times it can be opened") {
                Stepper("\(maxUses)", value: $maxUses, in: 1...1000)
            }
            Section {
                SecureField(isUploadLink ? "Password (required)" : "Password (optional)", text: $password)
            } footer: {
                Text(isUploadLink
                     ? "The password is hashed on this phone; the node never sees it."
                     : "A password gates resolving the link. Anyone given the resolved address can still read the item until you revoke the link.")
            }
        }
        .navigationTitle(isUploadLink ? "Request files" : "Share")
        .onAppear { if let destination { chosenDestination = destination } }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Publish") {
                    let kind = object.map { $0.isFolder ? "folder" : "file" } ?? "upload"
                    let path = object?.path ?? chosenDestination
                    let bytes = isUploadLink ? Int64(sizeLimitMB) * 1_048_576 : 0
                    Task {
                        await model.createShare(path: path, kind: kind, days: days,
                                                maxViewers: maxUses, password: password, maxBytes: bytes)
                        dismiss()
                    }
                }
                .disabled(model.busy || (isUploadLink && password.isEmpty))
            }
        }
    }
}
