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
    @State private var displayName = ""
    @State private var deviceLabel = L("My iPhone")

    var body: some View {
        // Closable while nothing is in flight, as Android ignores dismissing
        // its setup sheet while busy.
        NavigationStack {
            content
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            model.pairing = false
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel(L("Close setup"))
                        .disabled(model.busy)
                    }
                }
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(model.busy)
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 46))
                    .foregroundStyle(.tint)
                    .padding(.top, 48)
                Text(L("Set up your LifeDrive"))
                    .font(.title2.weight(.semibold))
                Text(L("Paste the invitation from your node to create your personal drive, or import an invitation from another person or one of your devices."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                TextField(L("Your name"), text: $displayName).textContentType(.name).textFieldStyle(.roundedBorder)
                TextField(L("This device’s name"), text: $deviceLabel).textFieldStyle(.roundedBorder)


                Button {
                    choosingFile = true
                } label: {
                    Label(L("Choose identity file"), systemImage: "doc.badge.plus")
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
                        model.message = L("There is nothing on the clipboard. Copy the identity block your node printed, then tap Paste again.")
                        return
                    }
                    Task { await model.pair(with: Data(text.utf8), displayName: displayName, deviceLabel: deviceLabel) }
                } label: {
                    Label(L("Paste node identity"), systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.busy)

                Text(L("Copy the block your node printed, then tap Paste."))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                // Waiting for someone to approve this device is the one part of
                // pairing that takes as long as a person takes, so it says what
                // it is waiting for and finishes by itself.
                if let code = model.pairingCode {
                    VStack(spacing: 9) {
                        ProgressView()
                        Text(L("Waiting for approval"))
                            .font(.callout.weight(.semibold))
                        Text(code)
                            .font(.title3.monospaced().weight(.semibold))
                            .textSelection(.enabled)
                        // That screen only reloads when it is opened or pulled,
                        // so a request made while it was already open is not
                        // listed until someone refreshes it.
                        Text(L("On a device you already use, open Settings → My devices, check the match code is the same, and approve. If no request is listed, pull the list down to refresh. This screen continues on its own."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 6)
                } else if model.busy {
                    ProgressView()
                }

                Text(L("Your phone creates its own device key. Add your other devices from Settings → My devices. Invitations expire. If you lose access to all your devices, contact the node operator."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)

                HStack {
                    Link(L("Privacy policy"), destination: URL(string: "https://cfa532.github.io/lepan/privacy.html")!)
                    Spacer()
                    Link(L("Support"), destination: URL(string: "https://cfa532.github.io/lepan/support.html")!)
                }
                .font(.caption)
            }
            .padding(24)
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json, .item]) { result in
            guard case .success(let url) = result else { return }
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    model.message = L("That file could not be read.")
                    return
                }
                await model.pair(with: data, displayName: displayName, deviceLabel: deviceLabel)
            }
        }
    }
}
