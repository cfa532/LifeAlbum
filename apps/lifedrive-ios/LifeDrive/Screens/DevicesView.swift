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
    @State private var invitationAttachment: InvitationAttachment?
    @State private var invitationTask: Task<Void, Never>?
    @State private var preparingInvitation = false
    /// When this screen last issued a device invitation. The list is polled
    /// only while that invitation can still bring an approval request.
    @State private var invitedAt: Date?
    @State private var working = false
    @State private var selectedID = ""
    @State private var newName = ""
    @State private var renaming = false
    @State private var removing = false
    @State private var forgetting = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                NavigationLink("Pair a browser") { BrowserPairingView() }
                Button("Pair another device") { invite("devices.invite") }
                if model.identity?.household?.administrator == true { Button("Invite another user") { invite("household.invite") } }
            } footer: { Text("Pair your own devices with your drive, or invite another person to create their own private drive on this node.") }
            if !model.pendingDevices.isEmpty {
                Section("Waiting for approval") {
                    ForEach(model.pendingDevices.indices, id: \.self) { index in
                        let row = model.pendingDevices[index]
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
                if model.devicesLoading && model.devices.isEmpty {
                    ProgressView("Loading")
                }
                ForEach(currentDevices.indices, id: \.self) { index in
                    deviceRow(currentDevices[index])
                }
            }
            if !formerDevices.isEmpty {
                Section {
                    DisclosureGroup("Former devices (\(formerDevices.count))") {
                        ForEach(formerDevices.indices, id: \.self) { index in
                            deviceRow(formerDevices[index])
                        }
                    }
                } footer: { Text("These no longer have access. The node keeps them as a record of what was once paired.") }
            }
            if !model.members.isEmpty {
                Section("People on this node") {
                    ForEach(model.members.indices, id: \.self) { index in
                        let row = model.members[index]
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
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.loadDevices() }
        .refreshable { model.loadDevices() }
        // After inviting a device, watch for its approval request, which
        // otherwise appeared only after a pull nobody knew to do. Polling is
        // bounded by the node's ten-minute invitation window and stops once a
        // request is showing: every call is a full round trip to the node, and
        // polling for as long as the screen was open kept a phone on mobile
        // data reconnecting every few seconds.
        .task(id: invitedAt) {
            guard let invitedAt else { return }
            while model.pendingDevices.isEmpty, Date() < invitedAt.addingTimeInterval(600) {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                model.loadDevices()
            }
        }
        .alert("Rename device", isPresented: $renaming) {
            TextField("Device name", text: $newName)
            Button("Save") { perform("devices.rename", ["device_id": selectedID, "label": newName]) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove this device’s access?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove access", role: .destructive) { perform("devices.revoke", ["device_id": selectedID]) }
        } message: { Text("It will stop receiving new files and updates. Copies already downloaded stay on that device.") }
        .confirmationDialog("Forget this device?", isPresented: $forgetting, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { perform("devices.forget", ["device_id": selectedID]) }
        } message: { Text("It already has no access. This removes it from the list for good.") }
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

    /// The node never deletes a device row: revoking one only marks it, and a
    /// browser session that times out is marked the same way, so every browser
    /// ever paired stays on this screen forever. A device that has just lost
    /// access still belongs in the list -- removing access has to visibly
    /// change something, and a session that expired this morning is the one
    /// the owner is asking about -- so keep it for a day, then fold it away.
    private static let formerDeviceGrace = 24.0 * 60 * 60

    private func lostAccessAt(_ row: [String: HproseValue]) -> Int64? {
        if let revoked = row["revoked_at"]?.intValue, revoked > 0 { return revoked }
        if let expires = row["expires_at"]?.intValue, expires > 0 { return expires }
        return nil
    }
    private func isFormer(_ row: [String: HproseValue]) -> Bool {
        guard row["state"]?.stringValue != "active" else { return false }
        // No timestamp means a row from before this field existed, which is old
        // by definition.
        guard let lost = lostAccessAt(row) else { return true }
        return Date().timeIntervalSince1970 - Double(lost) > Self.formerDeviceGrace
    }
    private var currentDevices: [[String: HproseValue]] { model.devices.filter { !isFormer($0) } }
    private var formerDevices: [[String: HproseValue]] { model.devices.filter { isFormer($0) } }

    @ViewBuilder private func deviceRow(_ row: [String: HproseValue]) -> some View {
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
                    if model.identity?.household?.manager == true || row["id"]?.stringValue == model.identity?.household?.deviceID {
                        Button("Rename") { selectedID = row["id"]?.stringValue ?? ""; newName = row["label"]?.stringValue ?? ""; renaming = true }
                    }
                    if model.identity?.household?.manager == true {
                        if row["manage_devices"]?.boolValue != true {
                            Button("Allow device management") { perform("devices.promote", ["device_id": row["id"]?.stringValue ?? ""]) }
                        }
                        Button("Remove access", role: .destructive) { selectedID = row["id"]?.stringValue ?? ""; removing = true }
                    }
                }.buttonStyle(.borderless)
            } else if model.identity?.household?.manager == true {
                Button("Forget") { selectedID = row["id"]?.stringValue ?? ""; forgetting = true }
                    .buttonStyle(.borderless)
            }
        }.padding(.vertical, 4)
    }

    private func perform(_ op: String, _ values: [String: String]) {
        Task { await model.manageDevice(op, values) }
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
                if op == "devices.invite" { invitedAt = Date() }
            } catch is CancellationError {
                // Cancellation leaves the current identity intact.
            } catch { self.error = error.localizedDescription }
        }
    }
}
