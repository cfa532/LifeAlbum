import SwiftUI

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
    private var directIPFSLink: URL? {
        guard model.identity?.household != nil, let nodeID = model.identity?.nodeID,
              let object, SharedFileLink.validCID(object.contentID) else { return nil }
        return SharedFileLink.ipfsURL(cid: object.contentID, name: object.displayName, nodeID: nodeID)
    }

    var body: some View {
        Form {
            if let link = directIPFSLink {
                Section {
                    Text(object?.displayName ?? "Shared file")
                    ShareLink(item: link) { Label("Share file link", systemImage: "square.and.arrow.up") }
                    Text(link.absoluteString).font(.footnote).textSelection(.enabled)
                } footer: {
                    Text("Recipients save this file by pinning its CID on their node. Anyone with the link can retain a copy; a direct IPFS link has no password or expiry.")
                }
            } else {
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
        }
        .navigationTitle(isUploadLink ? "Request files" : "Share")
        .onAppear { if let destination { chosenDestination = destination } }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if directIPFSLink != nil {
                    Button("Done") { dismiss() }
                } else {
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
}
