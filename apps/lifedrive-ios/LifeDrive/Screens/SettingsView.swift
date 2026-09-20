import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var editor: SettingsEditorDraft?
    @State private var confirmingForget = false
    @State private var showInFiles = false
    @State private var filesBusy = true
    @State private var filesError: String?
    /// Renewed each time the page appears, so the form is rebuilt scrolled to
    /// the top -- large title included -- instead of where it was left.
    @State private var formID = UUID()

    var body: some View {
        // Present from a stable container, not a Section or a recycled Form row.
        // One presentation state also prevents the two editors competing.
        ZStack {
            settingsForm.id(formID)
        }
        .navigationTitle("Settings")
        // The same compact heading as Files and Synced.
        .navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .sheet(item: $editor) { draft in
            Group {
                switch draft.content {
                case .profile(let profile):
                    ProfileEditor(profile: profile)
                case .storage(let gigabytes):
                    StorageLimitEditor(gigabytes: gigabytes)
                case .deviceName(let name):
                    DeviceNameEditor(name: name)
                }
            }
            .id(draft.id)
            .environmentObject(model)
            .presentationDetents([.height(380), .large])
            .presentationDragIndicator(.visible)
        }
        .onAppear {
            formID = UUID()
            model.loadSettings()
        }
        .refreshable { model.loadSettings() }
        .confirmationDialog("Forget this device?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await model.forgetIdentity() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.identity?.household == nil
                 ? "The key is removed from this phone's Keychain. Your recovery file can pair it again."
                 : "To reconnect you will need an invitation from another paired device, or the node operator.")
        }
        .alert("Files integration",
               isPresented: Binding(get: { filesError != nil }, set: { if !$0 { filesError = nil } })) {
            Button("OK", role: .cancel) { filesError = nil }
        } message: {
            Text(filesError ?? "")
        }
    }

    private var settingsForm: some View {
        Form {
            if model.identity?.household != nil {
                Section { NavigationLink("My devices") { DevicesView() } }
            } else {
                Section { Button("Set up users") { model.pairing = true } }
            }
            Section("This phone") {
                if let identity = model.identity {
                    Button {
                        editor = SettingsEditorDraft(content: .deviceName(identity.label))
                    } label: {
                        editableRow("Device name", value: identity.label)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the device name editor")
                } else {
                    LabeledContent("Device name", value: "—")
                }
                LabeledContent("Node", value: model.identity?.nodeID ?? "—")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                LabeledContent("LifeDrive", value: model.serverVersion.isEmpty ? "—" : model.serverVersion)
            }

            if let identity = model.identity {
                Section {
                    NavigationLink("Auto sync") {
                        AutoSyncView(sync: model.autoSync, nodeID: identity.nodeID)
                    }
                    // Where links are managed and files sent over them approved.
                    NavigationLink { SharingView() } label: {
                        LabeledContent("Sharing", value: model.pending.isEmpty ? "" : "\(model.pending.count) to approve")
                    }
                }
            }

            // Household-only, like the capability it gates: the file provider
            // reads the household credential from the shared Keychain group.
            if let credential = model.identity?.household {
                Section {
                    Toggle("Show LifeDrive in Apple Files", isOn: Binding(get: { showInFiles }, set: { value in
                        filesBusy = true
                        Task {
                            do {
                                try await FilesIntegration.shared.setEnabled(value, credential: credential)
                                showInFiles = value
                            } catch {
                                filesError = error.localizedDescription
                                showInFiles = await FilesIntegration.shared.enabled(for: credential)
                            }
                            filesBusy = false
                        }
                    }))
                    .disabled(filesBusy)
                    .task {
                        showInFiles = await FilesIntegration.shared.enabled(for: credential)
                        filesBusy = false
                    }
                } header: {
                    Text("Files integration")
                } footer: {
                    Text("Adds LifeDrive as a location in the Files app, where you can browse, open and save your drive. It runs independently of Auto sync.")
                }
            }

            Section {
                if let profile = model.profile {
                    Button {
                        editor = SettingsEditorDraft(content: .profile(profile))
                    } label: {
                        editableRow("Username", value: profile.displayName.isEmpty ? "Add username" : profile.displayName)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the username editor")

                } else if model.settingsLoading {
                    ProgressView("Loading")
                } else {
                    Button("Retry") { model.loadSettings() }
                }

                if let storage = model.storage {
                    if storage.usageAvailable {
                        LabeledContent("Used",
                                       value: ByteCountFormatter.string(fromByteCount: storage.usedBytes, countStyle: .file))
                    }
                    Button {
                        editor = SettingsEditorDraft(content: .storage(storage.maxGB))
                    } label: {
                        editableRow("Limit", value: "\(storage.maxGB) GB")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Storage limit, \(storage.maxGB) gigabytes")
                    .accessibilityHint("Opens the storage limit editor")
                }
                if model.storage?.restartRequired == true {
                    Label("Restart Leither to apply the new limit", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Storage")
            }

            // Nothing to forget until this phone holds an identity.
            if model.identity != nil {
                Section {
                    Button("Forget this device", role: .destructive) { confirmingForget = true }
                }
            }
        }
    }

    private func editableRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 20)
            Text(value)
                .foregroundStyle(Color.accentColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct SettingsEditorDraft: Identifiable {
    enum Content {
        case profile(OwnerProfile)
        case storage(Int64)
        case deviceName(String)
    }

    let id = UUID()
    let content: Content
}

private struct DeviceNameEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saving = false
    @State private var saveError: String?
    @FocusState private var editing: Bool

    init(name: String) { _name = State(initialValue: name) }

    private var validName: Bool {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value.utf8.count <= 240 && !value.contains { "\0\r\n".contains($0) }
    }

    var body: some View {
        VStack(spacing: 20) {
            Text("Device name").font(.headline)
            TextField("Device name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($editing)
                .disabled(saving)
            if !validName {
                Text("Enter a shorter device name on one line.").font(.footnote).foregroundStyle(.red)
            }
            if let saveError { Text(saveError).font(.footnote).foregroundStyle(.red) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.disabled(saving)
                Spacer()
                Button(saving ? "Saving…" : "Save") {
                    let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard value != model.identity?.label else { dismiss(); return }
                    editing = false
                    saveError = nil
                    saving = true
                    Task {
                        defer { saving = false }
                        saveError = await model.setDeviceName(value)
                        if saveError == nil { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(saving || !validName)
            }
        }
        .padding(20)
        .frame(idealWidth: 340)
        .tint(.accentColor)
        .interactiveDismissDisabled(saving)
        .onChange(of: name) { _, _ in saveError = nil }
    }
}

private struct StorageLimitEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var storageGB: String
    @State private var savingStorage = false
    @State private var storageError: String?
    @FocusState private var editingStorage: Bool

    // Construct the draft with the saved value before presenting the editor.
    // Do not initialize it via a separate state change in the presenting view.
    init(gigabytes: Int64) {
        _storageGB = State(initialValue: String(gigabytes))
    }

    // StorageSettings represents byte counts as Int64.
    private let maximumStorageGB = Int(Int64.max / 1_000_000_000)

    private var parsedStorageGB: Int? {
        let text = storageGB.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let value = Int(text), (1...maximumStorageGB).contains(value) else { return nil }
        return value
    }

    var body: some View {
        VStack(spacing: 20) {
            Text("Storage limit").font(.headline)
            HStack(spacing: 12) {
                Button {
                    if let gb = parsedStorageGB, gb > 1 { storageGB = String(gb - 1) }
                } label: {
                    Image(systemName: "minus").frame(minWidth: 24, minHeight: 32)
                }
                .accessibilityLabel("Decrease limit by 1 GB")
                .disabled(savingStorage || parsedStorageGB == nil || parsedStorageGB == 1)

                TextField("GB", text: $storageGB)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .focused($editingStorage)
                    .accessibilityLabel("Storage limit in gigabytes")
                    .disabled(savingStorage)
                Text("GB").foregroundStyle(.secondary)

                Button {
                    if let gb = parsedStorageGB, gb < maximumStorageGB { storageGB = String(gb + 1) }
                } label: {
                    Image(systemName: "plus").frame(minWidth: 24, minHeight: 32)
                }
                .accessibilityLabel("Increase limit by 1 GB")
                .disabled(savingStorage || parsedStorageGB == nil || parsedStorageGB == maximumStorageGB)
            }
            .buttonStyle(.bordered)

            if !storageGB.isEmpty && parsedStorageGB == nil {
                Text("Enter a whole number from 1 to \(String(maximumStorageGB)) GB.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let storageError {
                Text(storageError).font(.footnote).foregroundStyle(.red)
            }

            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(savingStorage)
                Spacer()
                Button(savingStorage ? "Saving…" : "Save") {
                    guard let gb = parsedStorageGB else { return }
                    editingStorage = false
                    // Saving an unchanged draft simply closes the editor.
                    guard gb != Int(model.storage?.maxGB ?? 0) else {
                        dismiss()
                        return
                    }
                    storageError = nil
                    savingStorage = true
                    Task {
                        defer { savingStorage = false }
                        storageError = await model.setStorageLimit(gb: gb)
                        if storageError == nil { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(savingStorage || parsedStorageGB == nil)
            }
        }
        .padding(20)
        .frame(idealWidth: 340)
        .tint(.accentColor)
        .interactiveDismissDisabled(savingStorage)
        .onChange(of: storageGB) { _, _ in storageError = nil }
    }
}

private struct ProfileEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var displayName: String
    private let originalBio: String
    @State private var saving = false
    @State private var saveError: String?
    @FocusState private var editing: Bool

    init(profile: OwnerProfile) {
        _displayName = State(initialValue: profile.displayName)
        originalBio = profile.bio
    }

    private var hasName: Bool {
        !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 20) {
            Text("Edit username").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                Text("Username").font(.subheadline)
                TextField("Username", text: $displayName)
                    .textContentType(.name)
                    .textFieldStyle(.roundedBorder)
                    .focused($editing)
                    .disabled(saving)
            }
            if !hasName {
                Text("Enter a username.").font(.footnote).foregroundStyle(.red)
            }
            if let saveError {
                Text(saveError).font(.footnote).foregroundStyle(.red)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(saving)
                Spacer()
                Button(saving ? "Saving…" : "Save") {
                    editing = false
                    guard displayName != model.profile?.displayName else {
                        dismiss()
                        return
                    }
                    saveError = nil
                    saving = true
                    Task {
                        defer { saving = false }
                        // Editing the name must preserve any existing profile biography.
                        saveError = await model.setProfile(displayName: displayName, bio: model.profile?.bio ?? originalBio)
                        if saveError == nil { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(saving || !hasName)
            }
        }
        .padding(20)
        .frame(idealWidth: 340)
        .tint(.accentColor)
        .interactiveDismissDisabled(saving)
        .onChange(of: displayName) { _, _ in saveError = nil }
    }
}
