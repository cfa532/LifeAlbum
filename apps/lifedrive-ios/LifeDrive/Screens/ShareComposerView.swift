import SwiftUI

/// The same managed-link settings and confirmation as the web client.
struct ShareComposerView: View {
    let object: DriveObject?
    var destination: String?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var expires = Date().addingTimeInterval(7 * 24 * 60 * 60)
    @State private var maxUses = 10
    @State private var passwordEnabled = false
    @State private var password = ""
    @State private var chosenDestination = "/"
    @State private var sizeLimitMB = 100
    @State private var publishing = false
    @State private var created: ShareRecord?
    @State private var createdURL: URL?
    @State private var failure: String?
    @State private var copiedLink = false
    @State private var copiedPassword = false

    private var isUploadLink: Bool { object == nil }
    private var needsPassword: Bool { isUploadLink || passwordEnabled }
    private var settingsValid: Bool {
        expires > Date() && (1...10000).contains(maxUses) &&
        (!needsPassword || (4...64).contains(password.utf16.count)) &&
        (!isUploadLink || (1...2048).contains(sizeLimitMB))
    }

    var body: some View {
        Form {
            if let created, let createdURL {
                Section {
                    Label("Share link created", systemImage: "checkmark.circle.fill")
                    Text(object?.displayName ?? chosenDestination)
                    Text("Expires \(expires.formatted()) · \(created.maxViewers) \(isUploadLink ? "files" : "downloads")")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if needsPassword {
                    Section("Password") {
                        Text(password).textSelection(.enabled)
                        Button(copiedPassword ? "Copied" : "Copy password") {
                            UIPasteboard.general.string = password
                            copiedPassword = true
                        }
                    }
                }
                Section {
                    Text(createdURL.absoluteString).font(.footnote).textSelection(.enabled)
                    Button(copiedLink ? "Copied" : "Copy link") {
                        UIPasteboard.general.string = createdURL.absoluteString
                        copiedLink = true
                    }
                    ShareLink(item: createdURL) { Label("Share link", systemImage: "square.and.arrow.up") }
                } header: {
                    Text("Share link")
                } footer: {
                    Text("Anyone with the link\(needsPassword ? " and password" : "") can open it until its expiry or opening limit. Copies already saved cannot be recalled.")
                }
            } else {
                settings.disabled(publishing)
                if let failure { Section { Text(failure).foregroundStyle(.red) } }
                Section {
                    Button {
                        Task { await publish() }
                    } label: {
                        if publishing { ProgressView("Creating share link…") }
                        else { Text("Create share link") }
                    }
                    .disabled(publishing || !settingsValid || model.client == nil)
                }
            }
        }
        .navigationTitle(isUploadLink ? "Request files" : "Share")
        .onAppear {
            if let destination { chosenDestination = destination }
            if isUploadLink && password.isEmpty { maxUses = 5; generatePassword() }
        }
        .interactiveDismissDisabled(publishing)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(created == nil ? "Cancel" : "Done") { dismiss() }.disabled(publishing)
            }
        }
    }

    private var settings: some View {
        Group {
            if let object {
                Section("Sharing") {
                    Label(object.displayName, systemImage: object.isFolder ? "folder" : "doc")
                }
            } else {
                Section("Files land in") {
                    Picker("Folder", selection: $chosenDestination) {
                        ForEach(model.folderPaths, id: \.self) { path in
                            Text(path == "/" ? "Drive root" : path).tag(path)
                        }
                    }
                    TextField("Maximum file size (MB)", value: $sizeLimitMB, format: .number)
                        .keyboardType(.numberPad)
                }
            }
            Section {
                DatePicker("Expiry date", selection: $expires, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                LabeledContent(isUploadLink ? "File limit" : "Download limit") {
                    TextField("1–10000", value: $maxUses, format: .number)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
            }
            Section {
                if !isUploadLink {
                    Toggle("Require a password", isOn: $passwordEnabled)
                        .onChange(of: passwordEnabled) { _, enabled in
                            if enabled && password.isEmpty { generatePassword() }
                        }
                }
                if needsPassword {
                    TextField("Password (4–64 characters)", text: $password)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Generate password", systemImage: "arrow.clockwise") { generatePassword() }
                }
            } footer: {
                Text("Passwords are case-sensitive. The password and expiry control opening the link; copies already saved cannot be recalled.")
            }
        }
    }

    private func generatePassword() {
        let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let lower = Array("abcdefghijkmnopqrstuvwxyz")
        let digits = Array("23456789")
        let all = upper + lower + digits
        var characters = [upper.randomElement()!, lower.randomElement()!, digits.randomElement()!]
        while characters.count < 6 { characters.append(all.randomElement()!) }
        password = String(characters.shuffled())
    }

    private func publish() async {
        guard !publishing && settingsValid else { return }
        publishing = true; failure = nil
        defer { publishing = false }
        do {
            let record = try await model.createShare(object: object, path: object?.path ?? chosenDestination,
                kind: object.map { $0.isFolder ? "folder" : "file" } ?? "upload", expires: expires,
                maxViewers: maxUses, password: needsPassword ? password : "",
                maxBytes: isUploadLink ? Int64(sizeLimitMB) * 1_048_576 : 0)
            guard let url = URL(string: await model.shareLink(for: record)) else {
                throw HouseholdError("The link was created. Open Sharing to copy it once your node reconnects.")
            }
            createdURL = url
            created = record
        } catch { failure = error.localizedDescription }
    }
}
