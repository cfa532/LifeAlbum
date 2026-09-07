import SwiftUI
import UniformTypeIdentifiers

/// Holding the identity is what this app is for.
///
/// The identity file is created on the node by `lifeDrive-owner.sh`. It can be
/// chosen as a file or pasted, exactly as the web client accepts it, because an
/// owner is usually reading it in a terminal on a machine they cannot easily
/// copy a file from. Once it is here, the key goes into the Keychain and the
/// text should be deleted from wherever it was pasted from -- a private key in a
/// paste buffer has leaked two development identities already.
struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var choosingFile = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 46))
                    .foregroundStyle(.tint)
                    .padding(.top, 48)
                Text("Hold your LifeDrive identity")
                    .font(.title2.weight(.semibold))
                Text("Import the identity file your node created during setup. It stays in this phone's Keychain, and it is what signs a browser in when you scan its code.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    choosingFile = true
                } label: {
                    Label("Choose identity file", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)

                // A button that reads the clipboard when it is tapped.
                //
                // Two earlier attempts were worse. A TextEditor inside a
                // ScrollView competes with the scroll gesture for the long press
                // that summons the paste callout, so it often could not be
                // pasted into at all. SwiftUI's PasteButton fixed that but
                // decides whether it is enabled when it renders: copy the
                // identity after this screen is already showing and the button
                // stays greyed out, and tapping it does nothing at all.
                //
                // Reading the pasteboard here instead is always current and
                // always says something. It costs the system's "Allow Paste"
                // prompt, which is a fair price on the one screen in this app
                // that moves a private key.
                Button {
                    let text = (UIPasteboard.general.string ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else {
                        model.message = "There is nothing on the clipboard. Copy the identity block your node printed, then tap Paste again."
                        return
                    }
                    Task { await model.pair(with: Data(text.utf8)) }
                } label: {
                    Label("Paste identity", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.busy)

                Text("Copy the block your node printed, then tap Paste.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if model.busy { ProgressView() }

                Text("Keep the original file as an offline recovery copy. To authorize another device, create a separate identity on the node rather than copying this one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
            .padding(24)
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json, .item]) { result in
            guard case .success(let url) = result else { return }
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    model.message = "That file could not be read."
                    return
                }
                await model.pair(with: data)
            }
        }
    }
}
