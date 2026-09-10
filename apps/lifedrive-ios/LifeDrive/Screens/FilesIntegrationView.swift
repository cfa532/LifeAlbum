import SwiftUI

struct FilesIntegrationView: View {
    @EnvironmentObject private var model: AppModel
    @State private var enabled = false
    @State private var busy = true
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                Toggle("Show LifeDrive in Files", isOn: Binding(get: { enabled }, set: { value in
                    guard let credential = model.identity?.household else { return }
                    busy = true
                    Task {
                        do {
                            if value {
                            }
                            try await FilesIntegration.shared.setEnabled(value, credential: credential)
                            enabled = value
                        } catch {
                            self.error = error.localizedDescription
                            enabled = await FilesIntegration.shared.enabled(for: credential)
                        }
                        busy = false
                    }
                }))
                .disabled(busy)
                if busy { ProgressView() }
            } footer: {
                Text("Open Files → Browse → ⋯ → Edit and turn on LifeDrive. This location contains your regular LifeDrive files. Photos and iOS Files backups are available separately in LifeDrive’s Synced tab.")
            }
            Section {
                Text("Files can create and update backup files on your node. A conflicting change on another device stops the upload so neither version is silently overwritten. Rename, move and deletion remain in LifeDrive.")
                Text("Transfers need a reachable node and local space for the files being transferred. iOS manages pending uploads; confirm that files appear on the node before relying on a backup.")
            }
            Section {
                Text("Turning this off removes the Files location and its access to your node. Let pending transfers finish first. Copies already on the node remain.")
            }
        }
        .navigationTitle("Files integration")
        .task {
            if let credential = model.identity?.household {
                enabled = await FilesIntegration.shared.enabled(for: credential)
            }
            busy = false
        }
        .onChange(of: model.identity?.cacheIdentity) { _, _ in dismiss() }
        .alert("Files integration", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }
}
