import SwiftUI

struct NetworkShareTarget: Identifiable, Sendable {
    let drive: NetworkDrive
    let entry: NetworkEntry
    var id: String { drive.id + ":" + entry.path }
}

/// The same explicit managed-link limits as the Android client.
struct ShareComposerView: View {
    private static let requestFileSizeLimitMB = 20 * 1024

    private enum NumberField: Hashable {
        case expiryDays, maxUses, sizeLimitMB
    }

    let object: DriveObject?
    var destination: String?
    var network: NetworkShareTarget? = nil

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var expiryDays = "7"
    /// The expiry sent with the link, fixed when it is created, so the summary matches it.
    @State private var expiresAt = Date()
    @State private var maxUses = "10"
    @State private var passwordEnabled = false
    @State private var password = ""
    @State private var chosenDestination = "/"
    @State private var sizeLimitMB = 100
    @State private var autoApprove = true
    @State private var publishing = false
    @State private var created: ShareRecord?
    @State private var createdURL: URL?
    @State private var failure: String?
    @State private var copiedLink = false
    @State private var copiedPassword = false
    @FocusState private var editingNumber: NumberField?

    private var isUploadLink: Bool { object == nil && network == nil }
    private var needsPassword: Bool { isUploadLink || passwordEnabled }
    // Validate the displayed text, so clearing or pasting invalid input never
    // falls back to the previous numeric value.
    private var parsedExpiryDays: Int? { Int(expiryDays) }
    private var parsedMaxUses: Int? { Int(maxUses) }
    private var expiryValid: Bool {
        parsedExpiryDays.map { $0 >= (isUploadLink ? 1 : 0) } ?? false
    }
    private var maxUsesValid: Bool {
        parsedMaxUses.map { ((isUploadLink ? 1 : 0)...10000).contains($0) } ?? false
    }
    private var settingsValid: Bool {
        // A file or folder share may never expire (0 days) and may have no
        // limit (0); an upload link always has both.
        expiryValid && maxUsesValid &&
        (!needsPassword || (4...64).contains(password.utf16.count)) &&
        (!isUploadLink || (1...Self.requestFileSizeLimitMB).contains(sizeLimitMB))
    }

    var body: some View {
        Form {
            if let created, let createdURL {
                Section {
                    Label(L("Share link created"), systemImage: "checkmark.circle.fill")
                    Text(object?.displayName ?? network?.entry.name ?? chosenDestination)
                    Text(summary(of: created))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if needsPassword {
                    Section(L("Password")) {
                        Text(password).textSelection(.enabled)
                        Button(copiedPassword ? L("Copied") : L("Copy password")) {
                            UIPasteboard.general.string = password
                            copiedPassword = true
                        }
                    }
                }
                Section {
                    Text(createdURL.absoluteString).font(.footnote).textSelection(.enabled)
                    Button(copiedLink ? L("Copied") : L("Copy link")) {
                        UIPasteboard.general.string = createdURL.absoluteString
                        copiedLink = true
                    }
                    ShareLink(item: createdURL) { Label(L("Share link"), systemImage: "square.and.arrow.up") }
                } header: {
                    SettingsInfoHeader(title: L("Share link"), message: L("Anyone with the link{0} can open it until its expiry or opening limit. Copies already saved cannot be recalled.", needsPassword ? L(" and password") : ""))
                }
            } else {
                settings.disabled(publishing)
                if let failure { Section { Text(failure).foregroundStyle(.red) } }
                Section {
                    Button {
                        Task { await publish() }
                    } label: {
                        if publishing { ProgressView(L("Creating share link…")) }
                        else { Text(L("Create share link")) }
                    }
                    .disabled(publishing || !settingsValid || model.client == nil)
                }
            }
        }
        .navigationTitle(isUploadLink ? L("Request files") : L("Share"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let destination { chosenDestination = destination }
            if isUploadLink && password.isEmpty { generatePassword() }
            if network != nil { model.refreshStorage() }
        }
        .interactiveDismissDisabled(publishing)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(created == nil ? L("Cancel") : L("Done")) { dismiss() }.disabled(publishing)
            }
            if editingNumber != nil {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L("Done")) { editingNumber = nil }
                }
            }
        }
    }

    private var settings: some View {
        Group {
            if let object {
                Section {
                    Label(object.displayName, systemImage: object.isFolder ? "folder" : "doc")
                }
            } else if let network {
                Section {
                    Label(network.entry.name, systemImage: network.entry.folder ? "folder" : "doc")
                }
            } else {
                Section(L("Files land in")) {
                    Picker(L("Folder"), selection: $chosenDestination) {
                        ForEach(model.folderPaths, id: \.self) { path in
                            Text(path == "/" ? L("Drive root") : path).tag(path)
                        }
                    }
                    LabeledContent(L("Maximum file size (MB)")) {
                        TextField("1–\(Self.requestFileSizeLimitMB)", value: $sizeLimitMB, format: .number)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .focused($editingNumber, equals: .sizeLimitMB)
                    }
                }
            }
            if isUploadLink {
                Section {
                    Toggle(L("Approve files automatically"), isOn: $autoApprove)
                } footer: {
                    if autoApprove {
                        Text(L("Files from this link go straight into the folder without waiting for your approval. Anyone with the link and password can add files, within the limits you set."))
                    }
                }
            }
            Section {
                numberField(L("Expires after"), text: $expiryDays, placeholder: "7", suffix: L("days"), field: .expiryDays)
            } footer: {
                Text(isUploadLink || !expiryValid
                     ? L("Enter a whole number of at least {0}.", isUploadLink ? 1 : 0)
                     : L("Use 0 for no expiry"))
                    .foregroundStyle(!expiryDays.isEmpty && !expiryValid ? Color.red : Color.secondary)
            }
            Section {
                numberField(isUploadLink ? L("File limit") : L("Download limit"), text: $maxUses,
                            placeholder: "10", suffix: isUploadLink ? L("files") : L("downloads"), field: .maxUses)
            } footer: {
                Text(isUploadLink || !maxUsesValid
                     ? L("Enter a number from {0} to {1}.", isUploadLink ? 1 : 0, 10000)
                     : L("Use 0 for unlimited downloads"))
                    .foregroundStyle(!maxUses.isEmpty && !maxUsesValid ? Color.red : Color.secondary)
            }
            // A network-drive share without HTTPS downloads folders as a ZIP of
            // up to 4 GB; say so, and how to lift it.
            if network != nil, model.storage?.httpsDownloads == false, let port = model.storage?.httpsDownloadPort {
                Section {
                    Text(L("Without HTTPS, a folder from a network drive downloads as a ZIP of up to 4 GB. To lift this limit, forward TCP port {0} on your router to this node; LePan sets up HTTPS within a few minutes. Or copy the folder to Files and share it from there.", port))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                if !isUploadLink {
                    Toggle(L("Require a password"), isOn: $passwordEnabled)
                        .onChange(of: passwordEnabled) { _, enabled in
                            if enabled && password.isEmpty { generatePassword() }
                        }
                }
                if needsPassword {
                    TextField(L("Password (4–64 characters)"), text: $password)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(L("Generate password"), systemImage: "arrow.clockwise") { generatePassword() }
                }
            }
        }
    }

    private func numberField(_ title: String, text: Binding<String>, placeholder: String,
                             suffix: String, field: NumberField) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline)
            HStack {
                TextField(placeholder, text: text)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .focused($editingNumber, equals: field)
                    .accessibilityLabel(title)
                Text(suffix).foregroundStyle(.secondary)
            }
        }
    }

    private func generatePassword() {
        let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let lower = Array("abcdefghijkmnopqrstuvwxyz")
        let digits = Array("23456789")
        let all = upper + lower + digits
        var characters = [upper.randomElement()!, lower.randomElement()!, digits.randomElement()!]
        while characters.count < 4 { characters.append(all.randomElement()!) }
        password = String(characters.shuffled())
    }

    private func summary(of created: ShareRecord) -> String {
        if !created.expiresAt.isEmpty && created.maxViewers > 0 {
            return L("Expires {0} · {1} {2}", expiresAt.formatted(), created.maxViewers, isUploadLink ? L("files") : L("downloads"))
        }
        return [created.expiresAt.isEmpty ? L("Never expires") : L("Expires {0}", expiresAt.formatted()),
                created.maxViewers > 0 ? L("{0} downloads", created.maxViewers) : L("No download limit")].joined(separator: " · ")
    }

    private func publish() async {
        guard !publishing && settingsValid, let days = parsedExpiryDays, let limit = parsedMaxUses else { return }
        editingNumber = nil
        publishing = true; failure = nil
        expiresAt = Date().addingTimeInterval(TimeInterval(days) * 24 * 60 * 60)
        defer { publishing = false }
        do {
            let record = try await model.createShare(object: object, path: object?.path ?? chosenDestination,
                kind: object.map { $0.isFolder ? "folder" : "file" } ?? "upload", expires: days == 0 ? nil : expiresAt,
                maxViewers: limit, password: needsPassword ? password : "",
                maxBytes: isUploadLink ? Int64(sizeLimitMB) * 1_048_576 : 0,
                autoApprove: isUploadLink && autoApprove, network: network)
            guard let url = URL(string: await model.shareLink(for: record)) else {
                throw HouseholdError(L("The link was created. Open Sharing to copy it once your node reconnects."))
            }
            createdURL = url
            created = record
        } catch { failure = error.localizedDescription }
    }
}
