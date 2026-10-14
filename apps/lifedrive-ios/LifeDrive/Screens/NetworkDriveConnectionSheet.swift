import SwiftUI

private struct NetworkServer: Identifiable {
    let host: String
    let name: String
    var id: String { host }
    init?(_ value: HproseValue) {
        guard let host = value["host"]?.stringValue, !host.isEmpty,
              let name = value["name"]?.stringValue else { return nil }
        self.host = host; self.name = name
    }
}

/// The Files menu presents setup directly. Discovery runs on the node's LAN,
/// so shortcuts remain useful when this phone is away from home.
struct NetworkDriveConnectionSheet: View {
    var onConnected: (NetworkDrive) -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var ownerScope: String?
    @State private var servers: [NetworkServer] = []
    @State private var shares: [String] = []
    @State private var searching = false
    @State private var discoveryError = ""
    @State private var partialDiscovery = false
    @State private var working = false
    @State private var listingShares = false
    @State private var error = ""
    @State private var showingError = false
    @State private var name = ""
    @State private var host = ""
    @State private var share = ""
    @State private var enteringShareManually = false
    @State private var isGuest = true
    @State private var choosingShare = false
    @State private var connectAfterChoosingShare = false
    @State private var username = ""
    @State private var password = ""
    @State private var domain = ""
    @State private var suggestedName = ""
    @State private var connectionID = UUID().uuidString
    @State private var discoveryTask: Task<Void, Never>?
    @State private var operation: Task<Void, Never>?

    private var authenticationReady: Bool {
        isGuest || !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var connectionReady: Bool {
        !working && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        authenticationReady
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if searching { ProgressView(L("Searching for network drives…")) }
                    ForEach(servers) { server in
                        Button { choose(server) } label: {
                            HStack {
                                Image(systemName: "server.rack")
                                VStack(alignment: .leading) {
                                    Text(server.name)
                                    if server.name != server.host { Text(server.host).font(.caption).foregroundStyle(.secondary) }
                                    if host == server.host && !share.isEmpty {
                                        Label(share, systemImage: "folder.fill").font(.caption)
                                    }
                                }
                                Spacer()
                                if host == server.host { Image(systemName: "checkmark") }
                            }
                        }.disabled(working)
                    }
                    if !searching && servers.isEmpty && discoveryError.isEmpty {
                        Text(L("No servers found. Enter a server address below."))
                            .foregroundStyle(.secondary)
                    }
                    if !discoveryError.isEmpty { Text(discoveryError).font(.footnote).foregroundStyle(.secondary) }
                    Button(L("Search again"), systemImage: "arrow.clockwise") {
                        discoveryTask?.cancel()
                        discoveryTask = Task { await discover() }
                    }.disabled(searching || working)
                } header: { Text(L("Available servers")) } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(partialDiscovery
                             ? L("Some devices may not appear. Enter their server address manually.")
                             : L("Searches your node’s local network. Select a server or enter its address below."))
                        Text(L("Read shared files over Wi-Fi or mobile data through your node. Your node must be reachable and able to connect to the server."))
                    }
                }
                Section(L("Server")) {
                    TextField(L("Server name or LAN IP"), text: Binding(get: { host }, set: { value in
                        if host != value { resetServerSelection() }
                        host = value
                    }))
                        .keyboardType(.URL)
                    Picker(L("Connect as"), selection: Binding(get: { isGuest }, set: chooseGuest)) {
                        Text(L("Registered user")).tag(false)
                        Text(L("Guest")).tag(true)
                    }
                    if isGuest {
                        Text(L("Connect without a username or password. The server must allow guest access."))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        TextField(L("Username"), text: $username).textContentType(.username)
                            .onChange(of: username) { _, _ in shares = [] }
                        SecureField(L("Password"), text: $password).textContentType(.password)
                            .onChange(of: password) { _, _ in shares = [] }
                        TextField(L("Domain (optional)"), text: $domain)
                            .onChange(of: domain) { _, _ in shares = [] }
                    }
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(working)
                Section {
                    Button {
                        operation = Task { await findShares() }
                    } label: {
                        Label(L("Find shared folders"), systemImage: "folder.badge.magnifyingglass")
                    }.disabled(working || host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !authenticationReady)
                    ForEach(shares, id: \.self) { value in
                        Button {
                            chooseShare(value)
                        } label: {
                            HStack {
                                Label(value, systemImage: "folder")
                                Spacer()
                                if share == value { Image(systemName: "checkmark") }
                            }
                        }.disabled(working)
                    }
                    Toggle(L("Enter share manually"), isOn: $enteringShareManually)
                        .disabled(working)
                    if enteringShareManually {
                        LabeledContent(L("Share name")) {
                            TextField(L("Share name"), text: $share)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }.disabled(working)
                    } else if !share.isEmpty && !shares.contains(share) {
                        LabeledContent(L("Shared folder"), value: share)
                    }
                    LabeledContent(L("Alias")) {
                        TextField(L("Alias"), text: $name).multilineTextAlignment(.trailing)
                    }.disabled(working)
                } header: { Text(L("Shared folder")) } footer: {
                    Text(L("Choose a shared folder. Alias is the name shown in Files. Files remain read-only."))
                }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
            }
            .confirmationDialog(L("Choose a shared folder"), isPresented: $choosingShare, titleVisibility: .visible) {
                ForEach(shares, id: \.self) { value in
                    Button(value) {
                        chooseShare(value)
                        if connectAfterChoosingShare {
                            connectAfterChoosingShare = false
                            operation = Task { await connect() }
                        }
                    }
                }
                Button(L("Cancel"), role: .cancel) { connectAfterChoosingShare = false }
            }
            .alert(L("Network drive connection"), isPresented: $showingError) {
                Button(L("OK"), role: .cancel) {}
            } message: {
                Text(error)
            }
            .navigationTitle(L("New connection"))
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(working)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Cancel")) { dismiss() }.disabled(working)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Connect")) { operation = Task { await connect() } }.disabled(!connectionReady)
                }
            }
            .task {
                ownerScope = model.identity?.cacheIdentity
                await discover()
            }
            .onChange(of: model.identity?.cacheIdentity) { _, _ in dismiss() }
            .onDisappear {
                discoveryTask?.cancel(); operation?.cancel(); password = ""
            }
        }
        // Progress is a centred dialog rather than a toolbar label, which clips long text. Only the
        // share search can be cancelled: it changes nothing on the node, while Connect saves a drive.
        .overlay {
            if working {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView()
                        Text(listingShares ? L("Finding shared folders…") : L("Connecting…"))
                            .multilineTextAlignment(.center)
                        if listingShares { Button(L("Cancel"), role: .cancel) { operation?.cancel() } }
                    }
                    .padding(24).frame(maxWidth: 280)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }
    private func resetServerSelection() {
        password = ""; share = ""; shares = []; error = ""
        enteringShareManually = false
        choosingShare = false; connectAfterChoosingShare = false
        connectionID = UUID().uuidString
    }
    private func chooseGuest(_ value: Bool) {
        guard isGuest != value else { return }
        isGuest = value
        password = ""; shares = []; error = ""
        connectionID = UUID().uuidString
    }
    /// A server that refuses guest access cannot be reached as a guest, so show the account fields
    /// at once instead of leaving the user to find the picker.
    private func showFailure(_ message: String) {
        if isGuest && (message == "Cannot open this share. Check its name and permissions." || message.hasPrefix("Guest access was refused.")) {
            chooseGuest(false)
            showError(L("This shared folder does not allow this guest connection. Choose Registered user and enter an account allowed to access it."))
        } else {
            // The node's reply is an English diagnostic, often long; the user needs only the outcome.
            showError(L("The connection failed. Check the server and sign-in details, then try again."))
        }
    }
    private func choose(_ server: NetworkServer) {
        guard !working else { return }
        if host != server.host { resetServerSelection() }
        host = server.host
        if name.isEmpty || name == suggestedName { name = server.name }
        suggestedName = server.name
        error = ""
        if authenticationReady {
            operation = Task { await findShares() }
        }
    }
    private func call(_ op: String, _ values: [String: String] = [:]) async throws -> [String: HproseValue] {
        guard let ownerScope, model.identity?.cacheIdentity == ownerScope, let client = model.client else {
            throw CancellationError()
        }
        let result = try await client.householdCall(op, values)
        try Task.checkCancellation()
        guard model.identity?.cacheIdentity == ownerScope else { throw CancellationError() }
        return result
    }
    private func discover() async {
        guard !searching else { return }
        searching = true; discoveryError = ""
        defer { searching = false }
        do {
            let result = try await call("network.discover")
            guard let rows = result["servers"]?.listValue else { throw HouseholdError(L("Network discovery is unavailable. You can still enter a server manually.")) }
            servers = rows.compactMap(NetworkServer.init)
            partialDiscovery = result["partial"]?.boolValue ?? false
        } catch is CancellationError {} catch {
            discoveryError = L("Network discovery is unavailable. You can still enter a server manually.")
        }
    }
    private var credentials: [String: String] {
        if isGuest { return ["host": host, "auth_mode": "guest"] }
        return ["host": host, "auth_mode": "account", "username": username, "password": password, "domain": domain]
    }
    private func chooseShare(_ value: String) {
        enteringShareManually = false
        share = value
        if name.isEmpty || name == suggestedName {
            name = value
            suggestedName = value
        }
        error = ""
    }
    private func loadShares() async throws {
        listingShares = true; shares = []
        defer { listingShares = false }
        let result = try await call("network.shares", credentials)
        guard let values = result["shares"]?.listValue else { throw HouseholdError(L("Cannot list shared folders. You can still enter a share name manually.")) }
        shares = Array(Set(values.compactMap(\.stringValue))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if shares.isEmpty { error = L("No shared folders found. Enter the share name manually.") }
        else if result["truncated"]?.boolValue == true { error = L("Some shared folders are not shown. You can enter a share name manually.") }
        else if shares.count == 1 && share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chooseShare(shares[0])
        }
    }
    private func showError(_ message: String) {
        error = message
        showingError = true
    }
    private func findShares() async {
        guard !working else { return }
        working = true; listingShares = true; error = ""; shares = []
        connectAfterChoosingShare = false
        defer { working = false; listingShares = false; operation = nil }
        do {
            try await loadShares()
            if shares.isEmpty { showError(error) }
            else if share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                choosingShare = true
            }
        } catch is CancellationError {} catch { showFailure(error.localizedDescription) }
    }
    private func connect() async {
        guard !working else { return }
        working = true; error = ""
        defer { working = false; operation = nil }
        do {
            if share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Reuse the visible results instead of silently searching again.
                if shares.isEmpty { try await loadShares() }
                if share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if shares.count == 1 { chooseShare(shares[0]) }
                    else {
                        if shares.isEmpty { showError(error) }
                        else { connectAfterChoosingShare = true; choosingShare = true }
                        return
                    }
                }
            }
            var values = credentials
            values["id"] = connectionID
            values["share"] = share
            values["name"] = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? share : name
            let scope = model.identity?.cacheIdentity
            let result = try await call("network.add", values)
            let drive = NetworkDrive(.map(result))
            guard !drive.id.isEmpty else { throw HouseholdError(L("The node refused this request.")) }
            guard let scope, model.identity?.cacheIdentity == scope else { throw CancellationError() }
            await NetworkListingCache.shared.updateDrive(drive, to: drive, scope: scope)
            try Task.checkCancellation()
            guard model.identity?.cacheIdentity == scope else { throw CancellationError() }
            password = ""
            onConnected(drive)
            dismiss()
        } catch is CancellationError {} catch { showFailure(error.localizedDescription) }
    }
}
