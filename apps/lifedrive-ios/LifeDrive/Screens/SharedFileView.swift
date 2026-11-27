import SwiftUI

struct SharedFileView: View {
    let link: SharedFileLink
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var file: ReceivedSharedFile?
    @State private var password = ""
    @State private var needsPassword = false
    @State private var failure: String?
    @State private var busy = false
    @State private var pinned = false
    @State private var saveName = ""
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            if let media = file?.media {
                SharedMediaBrowser(share: media)
                    .navigationTitle(file?.name ?? L("Shared file"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button(L("Close")) { dismiss() } }
                        if let cid = file?.cid {
                            ToolbarItem(placement: .primaryAction) {
                                Button(L(pinned ? "Saved to Files" : "Save to my drive")) { Task { await pin(cid) } }
                                    .disabled(busy || pinned || model.client == nil)
                            }
                        }
                    }
            } else {
            Form {
                if let file {
                    // A link opened in the app has one job: keep the file. Saving
                    // pins its CID on this user's node and adds it to Files.
                    Section {
                        Label(file.name, systemImage: file.isUploadLink ? "tray.and.arrow.down" : file.isFolder ? "folder" : "doc")
                        if file.cid != nil {
                            TextField(L("Save as"), text: $saveName).disabled(busy || pinned)
                        } else if file.isUploadLink, let url = file.url {
                            // Sending into someone's request link happens in a browser.
                            Link(L("Send files in your browser"), destination: url)
                        } else {
                            Text(L("This file can’t be saved yet: the sender’s node needs updating."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let cid = file.cid {
                        Section {
                            Button {
                                Task { await pin(cid) }
                            } label: {
                                Label(pinned ? L("Saved to Files") : L("Save to my drive"),
                                      systemImage: pinned ? "checkmark.circle.fill" : "square.and.arrow.down")
                                    .labelStyle(.titleAndIcon)
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(busy || pinned || model.client == nil || saveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                        } footer: {
                            if model.client == nil {
                                Text(L("Pair this phone with your node in Settings to save it."))
                            }
                        }
                    }
                } else if needsPassword {
                    Section(L("Share password")) {
                        SecureField(L("Password"), text: $password)
                        Button(L("Open shared file")) { attempt += 1 }.disabled(busy)
                    }
                }
                if busy { ProgressView(file == nil ? L("Opening shared file…") : L("Saving…")) }
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(.red)
                        if file == nil && !needsPassword {
                            Button(L("Try again")) { attempt += 1 }.disabled(busy)
                        }
                    }
                }
            }
            .navigationTitle(L("Shared file"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Close")) { dismiss() } } }
            }
        }
        .task(id: attempt) { await resolve() }
        .task(id: file?.cid) {
            // Direct CID links can be saved immediately; provider discovery for
            // their optional preview must not delay the existing save action.
            guard let cid = link.cid, file?.media == nil, !link.nodeID.isEmpty,
                  let node = await NodeEndpoint(nodeID: link.nodeID).current() else { return }
            guard !Task.isCancelled else { return }
            file?.media = SharedMediaClient(endpoint: node, token: "", password: "", name: file?.name ?? link.name,
                folder: false, network: false, root: node.appendingPathComponent("ipfs").appendingPathComponent(cid))
        }
        .onChange(of: model.identity) { _, _ in pinned = false }
    }

    private func resolve() async {
        busy = true; failure = nil
        defer { busy = false }
        do {
            file = try await link.resolve(password: password)
            saveName = file?.name ?? ""
            needsPassword = false
        }
        catch {
            guard !Task.isCancelled else { return }
            let code = (error as? LifeDriveError)?.code ?? error.localizedDescription
            needsPassword = code.contains("password_required") || code.contains("password_invalid")
            failure = code.contains("password_required") ? nil : Self.message(for: code, fallback: error.localizedDescription)
        }
    }

    /// What the node's share codes mean to the person holding the link. A code
    /// this screen does not know keeps the node's own description.
    static func message(for code: String, fallback: String) -> String {
        if code.contains("password_invalid") { return L("That password is incorrect. Passwords are case-sensitive.") }
        if code.contains("expired") { return L("This link has expired.") }
        if code.contains("exhausted") { return L("This link has reached its limit.") }
        if code.contains("not_found") { return L("This link is no longer available.") }
        if code.contains("share.busy") { return L("This shared drive is busy. Try again in a moment.") }
        if code.contains("node_unreachable") || code.contains("unavailable") { return L("The sender’s node can’t be reached right now. Try again later.") }
        return fallback
    }

    private func pin(_ cid: String) async {
        guard let client = model.client else { return }
        let identity = model.identity
        busy = true; failure = nil
        defer { busy = false }
        do {
            try await client.pinSharedCID(cid, name: saveName)
            guard identity == model.identity else { return }
            pinned = true
            await model.refresh()
        } catch { failure = error.localizedDescription }
    }

}
