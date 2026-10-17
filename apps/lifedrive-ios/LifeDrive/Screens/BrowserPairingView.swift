import CryptoKit
import SwiftUI

private struct BrowserPairingCode {
    let values: [String: String]
    var label: String { values["label"] ?? L("Browser") }

    init(_ text: String, credential: HouseholdCredential) throws {
        guard text.utf8.count < 4096, let url = URLComponents(string: text),
              url.scheme == "lifedrive", url.host == "browser-pair", url.path == "/v1",
              let items = url.queryItems else { throw HouseholdError(L("Scan the code shown by LifeDrive in your browser.")) }
        var fields: [String: String] = [:]
        for item in items {
            guard fields[item.name] == nil, let value = item.value else { throw HouseholdError(L("Invalid browser code.")) }
            fields[item.name] = value
        }
        guard fields["n"] == credential.nodeID, fields["a"] == LifeDrive.appID,
              fields["t"] == credential.transportKey else { throw HouseholdError(L("This code belongs to a different LifeDrive node.")) }
        guard let id = fields["r"], isBase64URL(id, length: 43),
              let key = fields["k"], let publicKey = decodeBase64URL(key), publicKey.count == 32,
              let signature = fields["s"], let bytes = decodeBase64URL(signature), bytes.count == 64,
              let expiry = fields["x"], let expires = Int64(expiry),
              let label = fields["l"], !label.trimmingCharacters(in: .whitespaces).isEmpty,
              label.utf8.count <= 240, !label.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) else {
            throw HouseholdError(L("Invalid browser code."))
        }
        let now = Int64(Date().timeIntervalSince1970)
        guard expires > now, expires <= now + 600 else { throw HouseholdError(L("This code expired. Show a new code in the browser.")) }
        let proof = ["lifedrive-browser-pair/v1", id, credential.nodeID, LifeDrive.appID, key, expiry, label].joined(separator: "\n")
        let browser = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        guard browser.isValidSignature(bytes, for: Data(proof.utf8)) else { throw HouseholdError(L("Invalid browser signature.")) }
        values = ["request_id": id, "public_key": key, "signature": signature, "expires": expiry, "label": label]
    }
}

struct BrowserPairingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var node: URL?
    @State private var locating = true
    @State private var copied = false
    @State private var scanning = false

    private var address: URL? {
        let base = node.flatMap(LifeDrive.nodeClientURL)
        guard let base, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        var items = parts.queryItems ?? []
        items.append(URLQueryItem(name: "household", value: "1"))
        if !items.contains(where: { $0.name == "n" }) { items.append(URLQueryItem(name: "n", value: model.identity?.nodeID)) }
        parts.queryItems = items
        return parts.url
    }

    var body: some View {
        Form {
            Section(L("Open LifeDrive on your computer")) {
                if let address {
                    Text(address.absoluteString).textSelection(.enabled)
                    Button(copied ? L("Copied") : L("Copy browser URL")) {
                        UIPasteboard.general.url = address
                        copied = true
                    }
                    ShareLink(L("Share browser URL"), item: address)
                    if let node, LifeDrive.isHouseholdAddress(node) {
                        SettingsInfoHeader(title: L("Open LifeDrive on your computer"), message: L("This address opens your node in a browser so you can pair the computer with your personal drive. For a local node address, the computer must be on the same network."))
                    }
                } else if locating {
                    ProgressView(L("Finding your node…"))
                } else {
                    Text(L("Your node could not be reached."))
                    Button(L("Try again")) { Task { await locate() } }
                }
            }
            Section {
                // A button with the scanner icon says what happens next; a
                // navigation row read as one more settings page.
                Button { scanning = true } label: {
                    Label(L("Scan browser QR code"), systemImage: "qrcode.viewfinder")
                        // A Form row shows a label as its title only.
                        .labelStyle(.titleAndIcon)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } header: {
                SettingsInfoHeader(title: L("Scan browser QR code"), message: L("Open the address in your browser, then scan its QR code here and approve. The browser receives its own removable session for your personal drive."))
            }
        }
        .navigationTitle(L("Pair a browser"))
        .nodeOfflineBar()
        .navigationDestination(isPresented: $scanning) { HouseholdBrowserScanner() }
        .task { await locate() }
    }

    private func locate() async {
        locating = true
        defer { locating = false }
        node = await model.nodeAddress()
    }
}

private struct HouseholdBrowserScanner: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var code: BrowserPairingCode?
    @State private var failure: String?
    @State private var working = false
    @State private var requestTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            CodeScanner(isActive: code == nil && failure == nil && !working) { scanned in
                guard code == nil, failure == nil, let credential = model.identity?.household else { return }
                do { code = try BrowserPairingCode(scanned, credential: credential) }
                catch { failure = error.localizedDescription }
            }.ignoresSafeArea(edges: .bottom)
            if code != nil || failure != nil {
                Color.black.opacity(0.45).ignoresSafeArea()
                VStack(spacing: 16) {
                    if working {
                        ProgressView(L("Pairing browser…"))
                        Button(L("Cancel")) { requestTask?.cancel() }
                    } else if let failure {
                        Text(failure).multilineTextAlignment(.center)
                        Button(L("Scan again")) { self.failure = nil; code = nil }
                    } else if let code {
                        Text(L("Pair {0}?", code.label)).font(.headline)
                        Text(L("Keep this browser paired until it has been inactive for seven days. You can remove its access from My devices at any time.")).multilineTextAlignment(.center)
                        Button(L("Approve browser")) { approve(code) }.buttonStyle(.borderedProminent)
                        Button(L("Cancel")) { self.code = nil }
                    }
                }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)).padding()
            }
        }
        .navigationTitle(L("Scan browser code"))
        .nodeOfflineBar()
        .onDisappear { requestTask?.cancel() }
    }

    private func approve(_ code: BrowserPairingCode) {
        guard !working else { return }
        working = true
        requestTask = Task {
            defer { working = false; requestTask = nil }
            do {
                guard let client = model.client else { throw HouseholdError(L("Pair this phone first.")) }
                _ = try await client.householdCall("devices.pair_browser", code.values)
                try Task.checkCancellation()
                model.showToast(L("Browser paired. Your drive will open automatically."))
                dismiss()
            } catch is CancellationError { }
            catch { failure = error.localizedDescription }
        }
    }
}
