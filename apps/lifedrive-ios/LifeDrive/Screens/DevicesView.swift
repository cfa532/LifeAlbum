import SwiftUI
import UIKit
private final class InvitationAttachment: Identifiable {
    let id = UUID()
    let directory: URL
    let file: URL

    init(data: Data) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lifedrive-invitation-\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent("lifedrive-user.identity.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try data.write(to: file, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        self.directory = directory
        self.file = file
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private struct InvitationShareSheet: UIViewControllerRepresentable {
    let file: URL
    let completion: (Error?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, error in completion(error) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct DevicesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var devices: [[String: HproseValue]] = []
    @State private var pending: [[String: HproseValue]] = []
    @State private var members: [[String: HproseValue]] = []
    @State private var invitationAttachment: InvitationAttachment?
    @State private var invitationTask: Task<Void, Never>?
    @State private var preparingInvitation = false
    @State private var working = false
    @State private var selectedID = ""
    @State private var newName = ""
    @State private var renaming = false
    @State private var removing = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                NavigationLink("Pair a browser") { BrowserPairingView() }
                Button("Pair another device") { invite("devices.invite") }
                if model.identity?.household?.administrator == true { Button("Invite another user") { invite("household.invite") } }
            } footer: { Text("Pair your own devices with your drive, or invite another person to create their own private drive on this node.") }
            if !pending.isEmpty {
                Section("Waiting for approval") {
                    ForEach(pending.indices, id: \.self) { index in
                        let row = pending[index]
                        VStack(alignment: .leading, spacing: 8) {
                            Text(row["label"]?.stringValue ?? "New device")
                            Text("Match code: \(row["verification_code"]?.stringValue ?? "")").font(.headline.monospaced())
                            Button("Approve this device") {
                                perform("devices.approve", ["request_id": row["request_id"]?.stringValue ?? "",
                                                            "verification_code": row["verification_code"]?.stringValue ?? ""])
                            }
                        }
                    }
                }
            }
            Section("My devices") {
                ForEach(devices.indices, id: \.self) { index in
                    let row = devices[index]
                    VStack(alignment: .leading, spacing: 5) {
                        // Every phone defaults to the name "My iPhone", so two
                        // of them are told apart only by this badge. It sat
                        // below the platform line as plain caption text, where
                        // it read as one more grey detail rather than the one
                        // thing that says which row is you.
                        HStack(spacing: 8) {
                            Text(row["label"]?.stringValue ?? "Device").font(.headline)
                            if row["id"]?.stringValue == model.identity?.household?.deviceID {
                                Text("This device")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(.tint, in: Capsule())
                            }
                        }
                        Text([row["platform"]?.stringValue ?? "", row["state"]?.stringValue ?? ""].joined(separator: " · "))
                            .foregroundStyle(.secondary)
                        if let timestamp = row["last_seen"]?.intValue, timestamp > 0 {
                            Text("Last active \(Date(timeIntervalSince1970: Double(timestamp)), style: .relative) ago").font(.caption)
                        }
                        if row["state"]?.stringValue == "active" {
                            HStack {
                                Button("Rename") { selectedID = row["id"]?.stringValue ?? ""; newName = row["label"]?.stringValue ?? ""; renaming = true }
                                if row["manage_devices"]?.boolValue != true {
                                    Button("Allow device management") { perform("devices.promote", ["device_id": row["id"]?.stringValue ?? ""]) }
                                }
                                Button("Remove access", role: .destructive) { selectedID = row["id"]?.stringValue ?? ""; removing = true }
                            }.buttonStyle(.borderless)
                        }
                    }.padding(.vertical, 4)
                }
            }
            if !members.isEmpty {
                Section("People on this node") {
                    ForEach(members.indices, id: \.self) { index in
                        let row = members[index]
                        LabeledContent(row["display_name"]?.stringValue ?? "Member", value: row["state"]?.stringValue ?? "")
                    }
                }
            }
        }
        .disabled(working)
        .overlay {
            if preparingInvitation {
                VStack(spacing: 14) {
                    ProgressView("Creating invitation…")
                    Button("Cancel") { invitationTask?.cancel() }
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .navigationTitle("My devices")
        .task { await refresh() }
        .refreshable { await refresh() }
        .alert("Rename device", isPresented: $renaming) {
            TextField("Device name", text: $newName)
            Button("Save") { perform("devices.rename", ["device_id": selectedID, "label": newName]) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove this device’s access?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove access", role: .destructive) { perform("devices.revoke", ["device_id": selectedID]) }
        } message: { Text("It will stop receiving new files and updates. Copies already downloaded stay on that device.") }
        .alert("Device management", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .sheet(item: $invitationAttachment) { attachment in
            InvitationShareSheet(file: attachment.file) { failure in
                if let failure { error = failure.localizedDescription }
                invitationAttachment = nil
            }
        }
        .onDisappear { invitationTask?.cancel() }
    }

    private func refresh() async {
        guard let client = model.client else { return }
        do {
            let result = try await client.householdCall("devices.list")
            devices = (result["devices"]?.listValue ?? []).compactMap(\.mapValue).sorted { ($0["added_at"]?.intValue ?? 0) < ($1["added_at"]?.intValue ?? 0) }
            pending = (result["pending"]?.listValue ?? []).compactMap(\.mapValue)
            if model.identity?.household?.administrator == true {
                let household = try await client.householdCall("household.members")
                members = (household["members"]?.listValue ?? []).compactMap(\.mapValue)
            }
        } catch is CancellationError {
            // Leaving the screen cancels this. Nothing failed and there is
            // nobody left to tell.
        } catch { self.error = error.localizedDescription }
    }
    private func perform(_ op: String, _ values: [String: String]) {
        Task {
            working = true; defer { working = false }
            do {
                _ = try await model.client?.householdCall(op, values)
                if op == "devices.revoke", selectedID == model.identity?.household?.deviceID { await model.forgetIdentity(); return }
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
    private func invite(_ op: String) {
        guard !working else { return }
        working = true
        preparingInvitation = true
        invitationTask = Task {
            defer { working = false; preparingInvitation = false; invitationTask = nil }
            do {
                guard let result = try await model.client?.householdCall(op) else { return }
                try Task.checkCancellation()
                var json: [String: Any] = [:]
                let source = result["file"]?.mapValue ?? result
                for (key, value) in source {
                    switch value { case .int(let n): json[key] = n; case .string(let s): json[key] = s; default: break }
                }
                let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
                invitationAttachment = try InvitationAttachment(data: data)
            } catch is CancellationError {
                // Cancellation leaves the current identity intact.
            } catch { self.error = error.localizedDescription }
        }
    }
}
