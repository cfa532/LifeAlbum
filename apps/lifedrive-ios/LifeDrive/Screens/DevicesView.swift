import SwiftUI
import UniformTypeIdentifiers

struct IdentityExport: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct DevicesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var devices: [[String: HproseValue]] = []
    @State private var pending: [[String: HproseValue]] = []
    @State private var members: [[String: HproseValue]] = []
    @State private var export = IdentityExport(Data())
    @State private var exporting = false
    @State private var working = false
    @State private var selectedID = ""
    @State private var newName = ""
    @State private var renaming = false
    @State private var removing = false
    @State private var error: String?
    @State private var recoverySecret = ""
    @State private var exportName = "lifedrive-user.identity"

    var body: some View {
        List {
            Section {
                Button("Add my device") { invite("devices.invite") }
                Button("Export recovery backup") { invite("recovery.export") }
                if model.identity?.household?.administrator == true { Button("Invite a household member") { invite("household.invite") } }
            } footer: { Text("Send the invitation file to the new device. Approve its matching code here. Each device keeps its own key.") }
            if !recoverySecret.isEmpty {
                Section("Save your recovery secret separately") {
                    Text(recoverySecret).font(.footnote.monospaced()).textSelection(.enabled)
                    Text("Keep this secret separate from the encrypted recovery file. A new export replaces the previous recovery secret. Recovery removes access from all previous devices.")
                }
            }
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
                        Text(row["label"]?.stringValue ?? "Device").font(.headline)
                        Text([row["platform"]?.stringValue ?? "", row["state"]?.stringValue ?? ""].joined(separator: " · "))
                            .foregroundStyle(.secondary)
                        if row["id"]?.stringValue == model.identity?.household?.deviceID { Text("This device").font(.caption) }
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
                Section("Household") {
                    ForEach(members.indices, id: \.self) { index in
                        let row = members[index]
                        LabeledContent(row["display_name"]?.stringValue ?? "Member", value: row["state"]?.stringValue ?? "")
                    }
                }
            }
        }
        .disabled(working)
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
        .fileExporter(isPresented: $exporting, document: export, contentType: .json, defaultFilename: exportName) { result in
            if case .failure(let failure) = result { error = failure.localizedDescription }
        }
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
        Task {
            working = true; defer { working = false }
            do {
                guard let result = try await model.client?.householdCall(op) else { return }
                var json: [String: Any] = [:]
                let source = result["file"]?.mapValue ?? result
                recoverySecret = result["recovery_secret"]?.stringValue ?? ""
                exportName = op == "recovery.export" ? "lifedrive-recovery" : "lifedrive-user.identity"
                for (key, value) in source {
                    switch value { case .int(let n): json[key] = n; case .string(let s): json[key] = s; default: break }
                }
                export = IdentityExport(try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]))
                exporting = true
            } catch { self.error = error.localizedDescription }
        }
    }
}
