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
            Form {
                if let file {
                    Section {
                        Label(file.name, systemImage: file.isUploadLink ? "tray.and.arrow.down" : file.isFolder ? "folder" : "doc")
                        if let cid = file.cid {
                            TextField("Save as", text: $saveName).disabled(busy || pinned)
                            Text(cid).font(.caption.monospaced()).textSelection(.enabled)
                            Button(pinned ? "Saved on your node" : "Save on my node") {
                                Task { await pin(cid) }
                            }.disabled(busy || pinned || model.client == nil || saveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Text(model.client == nil
                                 ? "Pair your node in Settings to retain this IPFS file."
                                 : "Pins the IPFS file on your paired node and adds it to Files. To save to iPhone later, use its context menu in Files.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if file.cid == nil && !file.isUploadLink {
                            Text("This node did not provide an IPFS CID. Update the sender’s node and reopen this link to save it.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let url = file.url {
                            Link(file.isUploadLink ? "Send files in your browser" : file.isFolder ? "Open shared folder" : "Open file", destination: url)
                        }
                    }
                } else if needsPassword {
                    Section("Share password") {
                        SecureField("Password", text: $password)
                        Button("Open shared file") { attempt += 1 }.disabled(busy)
                    }
                }
                if busy { ProgressView(file == nil ? "Opening shared file…" : "Saving…") }
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(.red)
                        if file == nil && !needsPassword {
                            Button("Try again") { attempt += 1 }.disabled(busy)
                        }
                    }
                }
            }
            .navigationTitle("Shared file")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .task(id: attempt) { await resolve() }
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
            failure = code.contains("password_required") ? nil : error.localizedDescription
        }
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
