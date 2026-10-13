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
    @State private var showingInstructions = false
    @State private var scanning = false
    @State private var displayName = "Owner"
    @State private var deviceLabel = defaultPairingDeviceName()

    private var hasDisplayName: Bool {
        !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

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
        .fullScreenCover(isPresented: $showingInstructions) {
            SetupInstructionsView()
        }
        .fullScreenCover(isPresented: $scanning) {
            PairingScanner(scanning: $scanning, displayName: $displayName, deviceLabel: $deviceLabel)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 46))
                    .foregroundStyle(.tint)
                    .padding(.top, 48)
                VStack(spacing: 4) {
                    Text(L("Connect to LifeDrive"))
                        .font(.title2.weight(.semibold))
                    Text(L("Your private Cloud Drive."))
                        .font(.callout.italic())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button(L("Setup Instructions")) {
                    showingInstructions = true
                }
                .font(.subheadline.weight(.semibold))
                .underline()

                TextField(L("Your name"), text: $displayName).textContentType(.name).textFieldStyle(.roundedBorder)
                    .disabled(model.busy)
                if !hasDisplayName {
                    Text(L("Enter your name before pairing."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                TextField(L("This device’s name"), text: $deviceLabel).textFieldStyle(.roundedBorder)
                    .disabled(model.busy)

                Button { scanning = true } label: {
                    Label(L("Scan QR code"), systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy || !hasDisplayName)

                Button {
                    choosingFile = true
                } label: {
                    Label(L("Choose identity file"), systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy || !hasDisplayName)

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
                .disabled(model.busy || !hasDisplayName)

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

                HStack {
                    Link(L("Privacy policy"), destination: URL(string: "https://lepan.org/privacy")!)
                    Spacer()
                    Link(L("Support"), destination: URL(string: "https://lepan.org/support")!)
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

private struct SetupInstructionsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("Get started in three steps"))
                        .font(.title2.weight(.semibold))

                    SetupStepCard(
                        number: 1,
                        title: L("Install LifeDrive on a computer"),
                        detail: L("Linux or Mac: install Node.js 18 or later and run the command below."),
                        linkIntro: L("Windows or Mac: Download setup package from"),
                        linkTitle: "https://lepan.org/download",
                        linkDestination: URL(string: "https://lepan.org/download/")!,
                        command: "npx --yes @inoku/lepan"
                    )
                    SetupStepCard(
                        number: 2,
                        title: L("Connect this device"),
                        detail: L("Scan the QR code shown after installation or open its saved PNG on your computer. You can also paste the private invitation or import the identity file.")
                    )
                    SetupStepCard(
                        number: 3,
                        title: L("Add devices and people"),
                        detail: L("After this device connects, open Settings → My devices. Add another device for the same person, or invite another person to create a separate private drive.")
                    )

                    Divider().padding(.vertical, 8)
                    Text(L("How LifeDrive works"))
                        .font(.title2.weight(.semibold))
                    SetupDetailRow(
                        icon: "folder",
                        title: L("Where your files live"),
                        detail: L("Files are stored on the hard drive of the computer running LifeDrive. They are not copied to a third-party cloud.")
                    )
                    SetupDetailRow(
                        icon: "wifi",
                        title: L("Home and remote access"),
                        detail: L("On the same Wi-Fi or local network, devices connect directly. For access away from home, forward the Leither port (4800 by default) on your router and allow it through the computer’s firewall. Windows and Mac setup configure the firewall automatically.")
                    )
                    SetupDetailRow(
                        icon: "shield",
                        title: L("Keep the computer on"),
                        detail: L("The computer running LifeDrive must stay powered on and connected to the network. Keep invitations and identity files private; anyone who has one may be able to access that personal drive.")
                    )
                }
                .padding(20)
            }
            .navigationTitle(L("Setup Instructions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Label(L("Back"), systemImage: "chevron.left")
                    }
                }
            }
        }
    }
}

private struct SetupStepCard: View {
    let number: Int
    let title: String
    let detail: String
    var linkIntro: String? = nil
    var linkTitle: String? = nil
    var linkDestination: URL? = nil
    var command: String? = nil
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(String(number))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.tint, in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                if let linkIntro {
                    Text(linkIntro)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let linkTitle, let linkDestination {
                    Link(linkTitle, destination: linkDestination)
                        .font(.footnote.weight(.semibold))
                        .underline()
                }
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let command {
                    Button {
                        UIPasteboard.general.string = command
                        copied = true
                    } label: {
                        HStack(spacing: 10) {
                            Text(command)
                                .font(.footnote.monospaced())
                            Spacer(minLength: 8)
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .foregroundStyle(.tint)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(.tertiary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(copied ? L("Copied") : L("Copy"))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct SetupDetailRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The scan cover is its own view so it reads `scanning`, the name and the device
/// name live, through bindings. The cover's content closure runs outside
/// PairingView's body and saw `scanning` as false, so the scanner was told to stay
/// off until some unrelated update happened to re-evaluate it: the camera showed
/// but nothing scanned.
private struct PairingScanner: View {
    @EnvironmentObject private var model: AppModel
    @Binding var scanning: Bool
    @Binding var displayName: String
    @Binding var deviceLabel: String

    var body: some View {
        NavigationStack {
            CodeScanner(isActive: scanning && !model.busy) { text in
                guard scanning, !model.busy else { return }
                scanning = false
                Task { await model.pair(with: Data(text.utf8), displayName: displayName, deviceLabel: deviceLabel) }
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(L("Scan QR code"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Cancel")) { scanning = false }
                }
            }
        }
    }
}
