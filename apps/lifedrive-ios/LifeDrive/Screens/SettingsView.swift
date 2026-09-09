import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var editor: SettingsEditorDraft?
    @State private var confirmingForget = false

    var body: some View {
        // Present from a stable container, not a Section or a recycled Form row.
        // One presentation state also prevents the two editors competing.
        ZStack {
            settingsForm
        }
        .navigationTitle("Settings")
        .sheet(item: $editor) { draft in
            Group {
                switch draft.content {
                case .profile(let profile):
                    ProfileEditor(profile: profile)
                case .storage(let gigabytes):
                    StorageLimitEditor(gigabytes: gigabytes)
                }
            }
            .id(draft.id)
            .environmentObject(model)
            .presentationDetents([.height(380), .large])
            .presentationDragIndicator(.visible)
        }
        .task { await model.loadSettings() }
        .confirmationDialog("Forget this identity?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await model.forgetIdentity() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var settingsForm: some View {
        Form {
            if model.identity?.household != nil {
                Section { NavigationLink("My devices") { DevicesView() } }
            } else {
                Section { NavigationLink("Set up users") { PairingView() } }
            }
            Section("This phone") {
                LabeledContent("Identity", value: model.identity?.label ?? "—")
                LabeledContent("Node", value: model.identity?.nodeID ?? "—")
                    .font(.footnote)
                LabeledContent("LifeDrive", value: model.serverVersion.isEmpty ? "—" : model.serverVersion)
            }

            Section("Profile") {
                if let profile = model.profile {
                    Button {
                        editor = SettingsEditorDraft(content: .profile(profile))
                    } label: {
                        editableRow("Display name", value: profile.displayName.isEmpty ? "Add name" : profile.displayName)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the profile editor")

                } else {
                    Button("Load profile") { Task { await model.loadSettings() } }
                }
            }

            if let storage = model.storage {
                Section {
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
                } header: {
                    Text("Storage")
                } footer: {
                    if storage.restartRequired {
                        Text("Restart Leither for the saved storage limit to take effect.")
                    }
                }
            }

            Section {
                Button("Forget this identity", role: .destructive) { confirmingForget = true }
            } footer: {
                Text(model.identity?.household == nil ? "The key is removed from this phone's Keychain. Your recovery file can pair it again." : "This removes the local key. To reconnect, use an invitation from another paired device. If none is available, contact the node operator.")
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
    }

    let id = UUID()
    let content: Content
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
            Text("Edit profile").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                Text("Display name").font(.subheadline)
                TextField("Display name", text: $displayName)
                    .textContentType(.name)
                    .textFieldStyle(.roundedBorder)
                    .focused($editing)
                    .disabled(saving)
            }
            if !hasName {
                Text("Enter a display name.").font(.footnote).foregroundStyle(.red)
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
