import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var editor: SettingsEditorDraft?
    @State private var confirmingForget = false
    @State private var showInFiles = false
    @State private var filesBusy = true
    @State private var filesError: String?
    @State private var showingFilesInfo = false
    @State private var showingPortInfo = false
    /// Renewed each time the page appears, so the form is rebuilt scrolled to
    /// the top -- large title included -- instead of where it was left.
    @State private var formID = UUID()

    private static let appVersion: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        return version
    }()

    var body: some View {
        // Present from a stable container, not a Section or a recycled Form row.
        // One presentation state also prevents the two editors competing.
        ZStack {
            settingsForm.id(formID)
        }
        .navigationTitle(L("Settings"))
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
            model.loadSettings(automatically: true)
        }
        .refreshable { model.loadSettings() }
        .confirmationDialog(L("Forget this device?"), isPresented: $confirmingForget, titleVisibility: .visible) {
            Button(L("Forget"), role: .destructive) { Task { await model.forgetIdentity() } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(model.identity?.household == nil
                 ? L("The key is removed from this phone's Keychain. Your recovery file can pair it again.")
                 : L("To reconnect you will need an invitation from another paired device, or the node operator."))
        }
        .alert(L("Files integration"),
               isPresented: Binding(get: { showingFilesInfo || filesError != nil }, set: {
                   if !$0 { showingFilesInfo = false; filesError = nil }
               })) {
            Button(L("OK"), role: .cancel) { showingFilesInfo = false; filesError = nil }
        } message: {
            Text(filesError ?? L("Adds LifeDrive as a location in the Files app, where you can browse, open and save your drive. It runs independently of Auto sync."))
        }
    }

    private var settingsForm: some View {
        Form {
            if model.identity?.household != nil {
                Section { NavigationLink(L("My devices")) { DevicesView() } }
            } else {
                Section { Button(L("Set up users")) { model.pairing = true } }
            }
            Section {
                if let identity = model.identity {
                    Button {
                        editor = SettingsEditorDraft(content: .deviceName(identity.label))
                    } label: {
                        editableRow(L("Device name"), value: identity.label)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(L("Opens the device name editor"))
                } else {
                    LabeledContent(L("Device name"), value: "—")
                }
                LabeledContent(L("Node"), value: model.nodeLabel ?? "—")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .copyNodeIDOnLongPress(model.identity?.nodeID)
                if let identity = model.identity {
                    NavigationLink(L("Auto sync")) {
                        AutoSyncView(sync: model.autoSync, nodeID: identity.nodeID)
                    }
                }
            }


            Section {
                if let profile = model.profile {
                    Button {
                        editor = SettingsEditorDraft(content: .profile(profile))
                    } label: {
                        editableRow(L("Username"), value: profile.displayName.isEmpty ? L("Add username") : profile.displayName)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(L("Opens the username editor"))

                } else if model.settingsLoading {
                    ProgressView(L("Loading"))
                } else {
                    Button(L("Retry")) { model.loadSettings() }
                }

                if let storage = model.storage {
                    Button {
                        editor = SettingsEditorDraft(content: .storage(storage.maxGB))
                    } label: {
                        editableRow(L("Limit"), value: "\(storage.maxGB) GB")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Storage limit, {0} gigabytes", storage.maxGB))
                    .accessibilityHint(L("Opens the storage limit editor"))
                    if storage.usageAvailable {
                        LabeledContent(L("Used"),
                                       value: ByteCountFormatter.string(fromByteCount: storage.usedBytes, countStyle: .file))
                    }
                }
                if model.storage?.restartRequired == true {
                    Label(L("Restart Leither to apply the new limit"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                // Same row and place as Android's Storage section.
                if let port = model.storage?.leitherPort {
                    LabeledContent {
                        Text(String(port))
                    } label: {
                        // The same info button as Show LifeDrive in Apple Files.
                        HStack {
                            Text(L("Leither port"))
                            Button { showingPortInfo = true } label: {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 16))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("About {0}", L("Leither port")))
                        }
                    }
                    .alert(L("Leither port"), isPresented: $showingPortInfo) {
                        Button(L("OK"), role: .cancel) {}
                    } message: {
                        Text(L("To reach LePan from outside, forward TCP port {0} on your router to port {0} on the Leither service. Without it, LePan works on your home network only, which is safer.", String(port)))
                    }
                }
            } header: {
                Text(L("Storage"))
            }

            // Household-only, like the capability it gates: the file provider
            // reads the household credential from the shared Keychain group.
            if let credential = model.identity?.household {
                Section {
                    Toggle(isOn: Binding(get: { showInFiles }, set: { value in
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
                    })) {
                        HStack {
                            Text(L("Show LifeDrive in Apple Files"))
                            Button { showingFilesInfo = true } label: {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 16))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("Files integration"))
                        }
                    }
                    .disabled(filesBusy)
                    .task {
                        showInFiles = await FilesIntegration.shared.enabled(for: credential)
                        filesBusy = false
                    }
                } header: {
                    Text(L("Files integration"))
                }
            }

            Section {
                HStack {
                    Button { model.clearCache() } label: {
                        HStack {
                            Text(L(model.clearingCache ? "Clearing cache…" : "Clear cache"))
                            Spacer()
                            if model.clearingCache { ProgressView() }
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.clearingCache)
                }
                Link(L("Support"), destination: URL(string: "https://lepan.org/support")!)
                Link(L("Privacy policy"), destination: URL(string: "https://lepan.org/privacy")!)
                Link(L("Delete your data"), destination: URL(string: "https://lepan.org/delete-data")!)
            }

            // Nothing to forget until this phone holds an identity.
            if model.identity != nil {
                Section {
                    Button(L("Forget this device"), role: .destructive) { confirmingForget = true }
                }
            }
            Section {
                VStack(spacing: 4) {
                    Text("\(L("LifeDrive")) \(model.serverVersion.isEmpty ? "—" : model.serverVersion)")
                    Text("\(L("App version")) \(Self.appVersion)")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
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
            Text(L("Device name")).font(.headline)
            TextField(L("Device name"), text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($editing)
                .disabled(saving)
            if !validName {
                Text(L("Enter a shorter device name on one line.")).font(.footnote).foregroundStyle(.red)
            }
            if let saveError { Text(saveError).font(.footnote).foregroundStyle(.red) }
            HStack {
                Button(L("Cancel"), role: .cancel) { dismiss() }.disabled(saving)
                Spacer()
                Button(saving ? L("Saving…") : L("Save")) {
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
            Text(L("Storage limit")).font(.headline)
            HStack(spacing: 12) {
                Button {
                    if let gb = parsedStorageGB, gb > 1 { storageGB = String(gb - 1) }
                } label: {
                    Image(systemName: "minus").frame(minWidth: 24, minHeight: 32)
                }
                .accessibilityLabel(L("Decrease limit by 1 GB"))
                .disabled(savingStorage || parsedStorageGB == nil || parsedStorageGB == 1)

                TextField("GB", text: $storageGB)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .focused($editingStorage)
                    .accessibilityLabel(L("Storage limit in gigabytes"))
                    .disabled(savingStorage)
                Text("GB").foregroundStyle(.secondary)

                Button {
                    if let gb = parsedStorageGB, gb < maximumStorageGB { storageGB = String(gb + 1) }
                } label: {
                    Image(systemName: "plus").frame(minWidth: 24, minHeight: 32)
                }
                .accessibilityLabel(L("Increase limit by 1 GB"))
                .disabled(savingStorage || parsedStorageGB == nil || parsedStorageGB == maximumStorageGB)
            }
            .buttonStyle(.bordered)

            Text(L("After changing the storage limit, you must restart the Leither service."))
                .font(.footnote)
                .foregroundStyle(.secondary)

            if !storageGB.isEmpty && parsedStorageGB == nil {
                Text(L("Enter a whole number from 1 to {0} GB.", String(maximumStorageGB)))
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let storageError {
                Text(storageError).font(.footnote).foregroundStyle(.red)
            }

            HStack {
                Button(L("Cancel"), role: .cancel) { dismiss() }
                    .disabled(savingStorage)
                Spacer()
                Button(savingStorage ? L("Saving…") : L("Save")) {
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
            Text(L("Edit username")).font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Username")).font(.subheadline)
                TextField(L("Username"), text: $displayName)
                    .textContentType(.name)
                    .textFieldStyle(.roundedBorder)
                    .focused($editing)
                    .disabled(saving)
            }
            if !hasName {
                Text(L("Enter a username.")).font(.footnote).foregroundStyle(.red)
            }
            if let saveError {
                Text(saveError).font(.footnote).foregroundStyle(.red)
            }
            HStack {
                Button(L("Cancel"), role: .cancel) { dismiss() }
                    .disabled(saving)
                Spacer()
                Button(saving ? L("Saving…") : L("Save")) {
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

/// Explanations stay available without filling Settings with footers.
struct SettingsInfoHeader: View {
    let title: String
    let message: String
    var showsTitle = true
    @State private var showingInfo = false

    var body: some View {
        HStack(spacing: 6) {
            if showsTitle { Text(title) }
            Button { showingInfo = true } label: {
                Image(systemName: "info.circle")
                    .padding(4)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L("About {0}", title))
        }
        .textCase(nil)
        .alert(title, isPresented: $showingInfo) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(message)
        }
    }
}

private struct NodeIDCopyModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let nodeID: String?

    private func copy() {
        guard let nodeID, !nodeID.isEmpty else { return }
        UIPasteboard.general.string = nodeID
    }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onLongPressGesture(perform: copy)
            .accessibilityAction(named: Text(L("Copy")), copy)
    }
}

extension View {
    func copyNodeIDOnLongPress(_ nodeID: String?) -> some View {
        modifier(NodeIDCopyModifier(nodeID: nodeID))
    }
}
