import SwiftUI
import UIKit
private final class InvitationAttachment: Identifiable {
    let id = UUID()
    let directory: URL
    let file: URL
    /// What the other device scans. Nil only if the invitation could not be encoded.
    let qrPayload: String?

    init(data: Data, qrPayload: String?) throws {
        self.qrPayload = qrPayload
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
    @State private var sharingInvitationFile = false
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
                NavigationLink(L("Pair a browser")) { BrowserPairingView() }
                Button(L("Pair another device")) { invite("devices.invite") }
                if model.identity?.household?.administrator == true { Button(L("Invite another user")) { invite("household.invite") } }
            } header: {
                SettingsInfoHeader(title: L("My devices"), message: L("Pair your own devices with your drive, or invite another person to create their own private drive on this node."))
            }
            if !model.pendingDevices.isEmpty {
                Section(L("Waiting for approval")) {
                    ForEach(model.pendingDevices.indices, id: \.self) { index in
                        let row = model.pendingDevices[index]
                        VStack(alignment: .leading, spacing: 8) {
                            Text(row["label"]?.stringValue ?? L("New device"))
                            Text(L("Match code: {0}", row["verification_code"]?.stringValue ?? "")).font(.headline.monospaced())
                            Button(L("Approve this device")) { Task { await model.approveDevice(row) } }
                        }
                    }
                }
            }
            Section(L("My devices")) {
                if model.devicesLoading && model.devices.isEmpty {
                    ProgressView(L("Loading"))
                }
                ForEach(currentDevices.indices, id: \.self) { index in
                    deviceRow(currentDevices[index])
                }
            }
            if !model.members.isEmpty {
                Section(L("People on this node")) {
                    ForEach(model.members.indices, id: \.self) { index in
                        let row = model.members[index]
                        LabeledContent(row["display_name"]?.stringValue ?? L("Member"), value: L(row["state"]?.stringValue ?? ""))
                    }
                }
            }
        }
        // model.busy covers the device operations themselves. Without it a
        // second tap on Approve sent a second devices.approve for a request the
        // first one had already claimed, and the node's refusal of the retry --
        // not of the approval, which had worked -- was what reached the screen.
        .disabled(working || model.busy)
        .overlay {
            if preparingInvitation {
                VStack(spacing: 14) {
                    ProgressView(L("Creating invitation…"))
                    Button(L("Cancel")) { invitationTask?.cancel() }
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .navigationTitle(L("My devices"))
        .navigationBarTitleDisplayMode(.inline)
        .nodeOfflineBar()
        .onAppear { model.loadDevices(automatically: true) }
        .refreshable { model.loadDevices() }
        // After inviting a device, watch for its approval request, which
        // otherwise appeared only after a pull nobody knew to do. Polling is
        // bounded by the node's ten-minute invitation window and stops once a
        // request is showing: every call is a full round trip to the node, and
        // polling for as long as the screen was open kept a phone on mobile
        // data reconnecting every few seconds.
        .alert(L("Rename device"), isPresented: $renaming) {
            TextField(L("Device name"), text: $newName)
            Button(L("Save")) { perform("devices.rename", ["device_id": selectedID, "label": newName]) }
            Button(L("Cancel"), role: .cancel) {}
        }
        .confirmationDialog(L("Remove this device’s access?"), isPresented: $removing, titleVisibility: .visible) {
            Button(L("Remove access"), role: .destructive) { perform("devices.revoke", ["device_id": selectedID]) }
        } message: { Text(L("It will stop receiving new files and updates. Copies already downloaded stay on that device.")) }
        .confirmationDialog(L("Forget this device?"), isPresented: $forgetting, titleVisibility: .visible) {
            Button(L("Forget"), role: .destructive) { perform("devices.forget", ["device_id": selectedID]) }
        } message: { Text(L("It already has no access. This removes it from the list for good.")) }
        .alert(L("Device management"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(L("OK")) { error = nil }
        } message: { Text(error ?? "") }
        .sheet(item: $invitationAttachment) { attachment in
            if let payload = attachment.qrPayload {
                InvitationQRView(payload: payload, shareFile: { sharingInvitationFile = true }, done: { invitationAttachment = nil })
                    .sheet(isPresented: $sharingInvitationFile) {
                        InvitationShareSheet(file: attachment.file) { failure in
                            if let failure { error = failure.localizedDescription }
                            sharingInvitationFile = false
                        }
                    }
            } else {
                InvitationShareSheet(file: attachment.file) { failure in
                    if let failure { error = failure.localizedDescription }
                    invitationAttachment = nil
                }
            }
        }
        // The other device scanned the code and is waiting: the sheet would cover the
        // approve button, so it closes.
        .onChange(of: model.pendingDevices.isEmpty) { _, empty in
            if !empty { invitationAttachment = nil }
        }
        .onDisappear { invitationTask?.cancel() }
    }

    /// The node never deletes a device row: revoking one only marks it, and a
    /// browser session that times out is marked the same way, so every browser
    /// ever paired stays on this screen forever. A device that has just lost
    /// access still belongs here -- removing access has to visibly change
    /// something, and a session that expired this morning is the one the owner
    /// is asking about -- so keep it for a day, then drop it from the screen.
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

    @ViewBuilder private func deviceRow(_ row: [String: HproseValue]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            // Phones of the same type default to the same name, so two
            // of them are told apart only by this badge. It sat
            // below the platform line as plain caption text, where
            // it read as one more grey detail rather than the one
            // thing that says which row is you.
            HStack(spacing: 8) {
                Text(row["label"]?.stringValue ?? L("Device")).font(.headline)
                if row["id"]?.stringValue == model.identity?.household?.deviceID {
                    Text(L("This device"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.tint, in: Capsule())
                }
            }
            Text([row["platform"]?.stringValue ?? "", L(row["state"]?.stringValue ?? "")].joined(separator: " · "))
                .foregroundStyle(.secondary)
            if let timestamp = row["last_seen"]?.intValue, timestamp > 0 {
                Text(L("Last active: {0}", RelativeDateTimeFormatter().localizedString(for: Date(timeIntervalSince1970: Double(timestamp)), relativeTo: Date()))).font(.caption)
            }
            if row["state"]?.stringValue == "active" {
                HStack {
                    if model.identity?.household?.manager == true || row["id"]?.stringValue == model.identity?.household?.deviceID {
                        Button(L("Rename")) { selectedID = row["id"]?.stringValue ?? ""; newName = row["label"]?.stringValue ?? ""; renaming = true }
                    }
                    if model.identity?.household?.manager == true {
                        if row["manage_devices"]?.boolValue != true {
                            Button(L("Allow device management")) { perform("devices.promote", ["device_id": row["id"]?.stringValue ?? ""]) }
                        }
                        Button(L("Remove access"), role: .destructive) { selectedID = row["id"]?.stringValue ?? ""; removing = true }
                    }
                }.buttonStyle(.borderless)
            } else if model.identity?.household?.manager == true {
                Button(L("Forget")) { selectedID = row["id"]?.stringValue ?? ""; forgetting = true }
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
                invitationAttachment = try InvitationAttachment(data: data, qrPayload: InvitationQR.payload(json))
                // Watched from the model, so the approve button appears on any page.
                if op == "devices.invite" { model.watchForApprovalRequests() }
            } catch is CancellationError {
                // Cancellation leaves the current identity intact.
            } catch { self.error = error.localizedDescription }
        }
    }
}
