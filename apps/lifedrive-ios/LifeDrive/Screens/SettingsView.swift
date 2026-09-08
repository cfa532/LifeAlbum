import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var displayName = ""
    @State private var bio = ""
    @State private var storageGB = 0
    @State private var confirmingForget = false

    var body: some View {
        Form {
            if model.identity?.household != nil {
                Section { NavigationLink("My devices") { DevicesView() } }
            } else {
                Section { NavigationLink("Set up household users") { PairingView() } }
            }
            Section("This phone") {
                LabeledContent("Identity", value: model.identity?.label ?? "—")
                LabeledContent("Node", value: model.identity?.nodeID ?? "—")
                    .font(.footnote)
                LabeledContent("LifeDrive", value: model.serverVersion.isEmpty ? "—" : model.serverVersion)
            }

            Section("Profile") {
                TextField("Display name", text: $displayName)
                TextField("About", text: $bio, axis: .vertical).lineLimit(2...5)
                Button("Save profile") {
                    Task { await model.setProfile(displayName: displayName, bio: bio) }
                }
                .disabled(model.busy)
            }

            if let storage = model.storage {
                Section {
                    if storage.usageAvailable {
                        LabeledContent("Used",
                                       value: ByteCountFormatter.string(fromByteCount: storage.usedBytes, countStyle: .file))
                    }
                    Stepper("Limit \(storageGB) GB", value: $storageGB, in: 1...8192)
                    Button("Set limit") { Task { await model.setStorageLimit(gb: storageGB) } }
                        .disabled(model.busy || storageGB == Int(storage.maxGB))
                } header: {
                    Text("Storage")
                } footer: {
                    if storage.restartRequired {
                        Text("The node applies a new limit when Leither next restarts.")
                    }
                }
            }

            Section {
                Button("Forget this identity", role: .destructive) { confirmingForget = true }
            } footer: {
                Text(model.identity?.household == nil ? "The key is removed from this phone's Keychain. Your recovery file can pair it again." : "This removes the local key. To reconnect, use an invitation from another device or your encrypted recovery backup and its secret.")
            }
        }
        .navigationTitle("Settings")
        .task {
            await model.loadSettings()
            displayName = model.profile?.displayName ?? ""
            bio = model.profile?.bio ?? ""
            storageGB = Int(model.storage?.maxGB ?? 1)
        }
        .confirmationDialog("Forget this identity?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await model.forgetIdentity() } }
            Button("Cancel", role: .cancel) {}
        }
    }
}
