import CryptoKit
import Foundation
import Security

struct HouseholdCredential: Codable, Sendable, Equatable {
    var transportMode: String? = nil
    var transportKey: String? = nil
    var endpoint: String
    var fingerprint: String
    var nodeID: String
    var userID: String
    var deviceID: String
    var driveMID: String
    var identityMID: String
    var label: String
    var displayName: String
    var administrator: Bool
    var manager: Bool
    var seed: Data

    var identity: DeviceIdentity {
        DeviceIdentity(appID: LifeDrive.appID, uid: userID, label: label,
                       publicUsername: "", nodeID: nodeID, household: self)
    }
}

enum HouseholdStore {
    private static let service = "uk.inoku.lifedrive.household"
    private static let scopeLock = NSLock()
    private static var cachedScope: String?
    static func load(_ account: String = "active") -> HouseholdCredential? {
        var result: CFTypeRef?
        guard SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                   kSecAttrAccount: account, kSecReturnData: true] as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(HouseholdCredential.self, from: data)
    }
    static func save(_ value: HouseholdCredential, account: String = "active") throws {
        let data = try JSONEncoder().encode(value)
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw HouseholdError(L("Could not save this device identity.")) }
        } else if status != errSecSuccess { throw HouseholdError(L("Could not update this device identity.")) }
        scopeLock.lock(); cachedScope = nil; scopeLock.unlock()
    }
    static func forget() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
        scopeLock.lock(); cachedScope = nil; scopeLock.unlock()
    }

    static func cacheKey(_ value: String) -> String {
        // Each call used to make a synchronous securityd round-trip; deriving
        // cache keys for every chat row froze the chat list for seconds. The
        // scope only changes through save() and forget().
        scopeLock.lock()
        let cached = cachedScope
        scopeLock.unlock()
        let scope: String
        if let cached { scope = cached }
        else {
            scope = load().map { "\($0.nodeID):\($0.userID):\($0.driveMID)" } ?? "legacy"
            scopeLock.lock(); cachedScope = scope; scopeLock.unlock()
        }
        return SHA256.hash(data: Data("\(scope):\(value)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func transport(for url: URL) -> URLSession {
        if url.scheme == "lifedrive-household" {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [HouseholdFileProtocol.self]
            return URLSession(configuration: config)
        }
        guard let credential = load(), let origin = URL(string: credential.endpoint),
              url.scheme == "https", url.host == origin.host, url.port == origin.port else { return .shared }
        return URLSession(configuration: .ephemeral, delegate: HouseholdTLS(credential.fingerprint), delegateQueue: nil)
    }
}

/// The address a call was queued for failed before the call was sent.
private struct AddressRetired: Error {}

struct HouseholdError: LocalizedError {
    let message: String
    let isConnectionFailure: Bool
    init(_ message: String, isConnectionFailure: Bool = false) {
        self.message = message
        self.isConnectionFailure = isConnectionFailure
    }
    var errorDescription: String? { message }
}

/// The pasted setup block pins the certificate. This never falls back to an
/// unpinned connection, follows a redirect, or sends a Leither author session.
final class HouseholdTLS: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    let fingerprint: String
    init(_ fingerprint: String) { self.fingerprint = fingerprint }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = certificates.first else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let actual = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        guard actual == fingerprint else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The setup screen cannot know what an invitation is for until it is read, so it
/// prefills the name last typed there, else `defaultPairingUserName`. An invitation that creates another
/// user on a node that already has an Owner must not leave that user named Owner
/// too, so `HouseholdClient.pair` swaps in `generatedInvitedUserName()` (user plus
/// three random digits) when the prefilled name was not changed.
let defaultPairingUserName = "Owner"
let pairingUserNameKey = "lifedrive.pairing-user-name"
/// The name last typed on the setup screen, else `defaultPairingUserName`.
func rememberedPairingUserName() -> String {
    let saved = UserDefaults.standard.string(forKey: pairingUserNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return saved.isEmpty ? defaultPairingUserName : saved
}
func generatedInvitedUserName() -> String { "user\(Int.random(in: 100...999))" }

actor HouseholdClient {
    static let reads: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config)
    }()
    let credential: HouseholdCredential
    private let contentGeneration: UInt64
    private let resolver: NodeEndpoint
    private let transport: URLSession
    init(_ credential: HouseholdCredential) {
        self.credential = credential
        contentGeneration = ContentReset.generation(credential)
        resolver = NodeEndpoint.of(credential.nodeID)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.httpCookieStorage = nil
        transport = URLSession(configuration: config, delegate: HouseholdTLS(credential.fingerprint), delegateQueue: nil)
    }

    func probeNode() async throws {
        if credential.transportMode == "leither" {
            guard let node = await resolver.current() else { throw URLError(.cannotFindHost) }
            do {
                let reply = try await HproseClient(endpoint: node, timeout: 8).invoke("GetVar", [.string(""), .string("hostid")])
                guard reply.stringValue == credential.nodeID else { throw URLError(.cannotConnectToHost) }
            } catch is CancellationError {
                throw CancellationError()
            } catch { await resolver.retire(node); throw error }
        } else {
            guard let url = URL(string: credential.endpoint + "/v1/request") else { throw URLError(.badURL) }
            _ = try await transport.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8))
        }
    }

    /// Whether the address a request failed at now answers as some other
    /// machine: the node's IP has changed and something else has the old one.
    /// Asked of Leither itself (`hostid`), not judged from the failure: the
    /// node's own LifeDrive can fail after carrying a request out (a timeout
    /// between Leither and the identity service, a restart), and resending
    /// that would repeat it. Only a different answer proves the request never
    /// reached this node; no answer at all proves nothing, and this node
    /// answering means the failure is the node's own.
    private func answersAsAnotherNode(_ node: URL) async -> Bool {
        do {
            let reply = try await HproseClient(endpoint: node, timeout: 6).invoke("GetVar", [.string(""), .string("hostid")])
            return reply.stringValue != credential.nodeID
        } catch HproseError.malformedResponse {
            return true
        } catch HproseError.remote(_) {
            return true
        } catch {
            return false
        }
    }

    /// Only a Leither transport can be asked; a household reached directly over
    /// HTTPS has no `GetVar`, so its node is shown by ID.
    func nodeName() async throws -> String {
        guard credential.transportMode == "leither" else { return "" }
        guard let node = await resolver.current() else { throw URLError(.cannotFindHost) }
        return try await HproseClient(endpoint: node, timeout: 8).nodeName()
    }

    func call(_ op: String, _ values: [String: String] = [:], chunk: Data? = nil, binaryChunk: Bool = false) async throws -> [String: HproseValue] {
        try await NodeConnection.shared.request(node: credential.nodeID, replayable: NodeConnection.replayable(op, values)) {
            try await self.callRecoveringLogin(op, values, chunk: chunk, binaryChunk: binaryChunk)
        }
    }

    private func callRecoveringLogin(_ op: String, _ values: [String: String], chunk: Data?, binaryChunk: Bool) async throws -> [String: HproseValue] {
        do {
            return try await callOnce(op, values, chunk: chunk, binaryChunk: binaryChunk)
        } catch let error as HouseholdError where error.message == "Leither user login failed"
            && (op == "drive_open" || NodeConnection.readOnly(op)) {
            // Older nodes can race their own session renewal when startup
            // reads arrive together. Retry once with a fresh signed nonce;
            // a reply from the account service does not mean the node is offline.
            // Never replay mutations or hide a persistent authentication error.
            try await Task.sleep(for: .seconds(2))
            try Task.checkCancellation()
            return try await callOnce(op, values, chunk: chunk, binaryChunk: binaryChunk)
        }
    }

    private func callOnce(_ op: String, _ values: [String: String], chunk: Data?, binaryChunk: Bool, refreshEndpoint: Bool = true) async throws -> [String: HproseValue] {

        guard credential.userID.isEmpty || contentGeneration == ContentReset.generation(credential) else { throw CancellationError() }
        var values = values
        values["content_generation"] = String(contentGeneration)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: credential.seed)
        let backgroundBackup = op == "upload_write" && values["storage_area"] == "backups"
        let backgroundDownload = ["network.read", "file_read"].contains(op) && BackupTransferContext.policy?.source == "network-download"
        let transfer = credential.transportMode == "leither" && (backgroundBackup || backgroundDownload)
            ? BackupTransferContext.policy : nil
        // A binary chunk leaves the signed body and travels as a binary argument beside the packet;
        // the body names its SHA-256 so the device signature still covers it.
        let sendsBinary = chunk != nil && binaryChunk && credential.transportMode == "leither"
        let chunkDigest = sendsBinary ? chunk.map { encodeBase64URL(Data(SHA256.hash(data: $0))) } : nil
        // The node accepts a request for 90 s from the time in it, so it is
        // signed when it is sent, after any wait for this app's turn.
        let nonce = UUID().uuidString
        func signedRequest() throws -> (bytes: Data, signature: Data) {
            let issuedAt = Int(Date().timeIntervalSince1970)
            var body: [String: Any] = ["op": op, "node_id": credential.nodeID,
                                      "time": issuedAt, "nonce": nonce,
                                      "values": values]
            if transfer != nil && backgroundBackup { body["expires_at"] = issuedAt + 15 * 60 }
            if let chunkDigest { body["chunk_sha256"] = chunkDigest }
            else if let chunk { body["chunk"] = chunk.base64EncodedString() }
            let bytes = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            var signed = Data("lifedrive-request/v1\n".utf8); signed.append(bytes)
            return (bytes, try key.signature(for: signed))
        }
        if credential.transportMode == "leither" {
            guard let node = await resolver.current() else {
                // The resolver returns nothing for a cancelled task as well as
                // for a node it cannot find, and cancellation is the ordinary
                // consequence of leaving a screen -- SwiftUI cancels its .task.
                // Reporting that as an unreachable node is what put "Your node
                // could not be reached" on My devices every time it opened,
                // while a pull to refresh, which nothing cancels, worked.
                try Task.checkCancellation()
                throw HouseholdError(L("Your node could not be reached."), isConnectionFailure: true)
            }
            // A reply that opens with this device's key came from this node,
            // so whatever it says is the node's own answer.
            var opened = false
            do {
                guard let serverKey = credential.transportKey else { throw HouseholdError(L("Missing node transport key.")) }
                var sealed: HouseholdEnvelope?
                // Only already-encrypted backup chunks may outlive this process.
                // Do not put plain media, signing keys, or unrelated mutations
                // into the system's background request queue.
                let envelope = try await HproseClient(endpoint: node, timeout: 60, reachabilityNodeID: credential.nodeID,
                    backupTransfer: transfer).runMApp("household_request", arguments: sendsBinary ? [HproseValue.bytes(chunk!)] : [],
                                                      priority: backgroundDownload ? 0 : coverPriority(op, values)) {
                    // Another call may have found this address dead while this one waited its turn.
                    guard await resolver.holds(node) else { throw AddressRetired() }
                    let request = try signedRequest()
                    let envelope = try HouseholdEnvelope(node: credential.nodeID, serverKey: serverKey, proof: [
                        "body": String(decoding: request.bytes, as: UTF8.self), "device_key": encodeBase64URL(key.publicKey.rawRepresentation),
                        "signature": encodeBase64URL(request.signature)])
                    sealed = envelope
                    return ["packet": envelope.packet]
                }
                guard let sealed else { throw HouseholdError(L("The node returned an unreadable reply.")) }
                let result = try sealed.open(envelope)
                opened = true
                try await ContentReset.accept(result, credential: credential, sent: contentGeneration)
                guard result["success"] as? Bool == true, let data = result["data"] as? [String: Any] else {
                    throw HouseholdError((result["error"] as? [String: Any])?["code"] as? String ?? L("The node refused this request."))
                }
                var decoded = data.mapValues(Self.value)
                if let encoded = data["bytes"] as? String, let bytes = Data(base64Encoded: encoded) { decoded["bytes"] = .bytes(bytes) }
                return decoded
            } catch is CancellationError {
                throw CancellationError()
            } catch is AddressRetired {
                // Nothing was sent, so any request may go to the new address.
                return try await callOnce(op, values, chunk: chunk, binaryChunk: binaryChunk, refreshEndpoint: refreshEndpoint)
            } catch HproseError.transport(let message) {
                // Read-only retries must rediscover the node after leaving its
                // LAN, rather than repeating a request to the saved LAN IP.
                await resolver.retire(node)
                throw HouseholdError(message, isConnectionFailure: true)
            } catch {
                // The node's IP changes over time, and this session keeps the
                // address it resolved. Once the node has moved, something else
                // can answer at the old address. A transport failure already
                // retires the cached address; an answer from another machine
                // must too, or the session stays on an address nothing will
                // replace. That request never reached the node, so it is sent
                // once more, rebuilt with a new nonce and time, to the node's
                // rediscovered address. Any other failure is reported as-is.
                guard refreshEndpoint, !opened, await answersAsAnotherNode(node) else { throw error }
                await resolver.retire(node)
                try Task.checkCancellation()
                return try await callOnce(op, values, chunk: chunk, binaryChunk: binaryChunk, refreshEndpoint: false)
            }
        }
        guard let url = URL(string: credential.endpoint + "/v1/request"), url.scheme == "https" else { throw HouseholdError(L("A secure node address is required.")) }
        let signed = try signedRequest()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"; request.httpBody = signed.bytes
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(encodeBase64URL(key.publicKey.rawRepresentation), forHTTPHeaderField: "X-LifeDrive-Key")
        request.setValue(encodeBase64URL(signed.signature), forHTTPHeaderField: "X-LifeDrive-Signature")
        let (data, response) = try await transport.data(for: request)
        await NodeConnection.shared.responded(credential.nodeID)
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw HouseholdError(L("The node returned an unreadable reply.")) }
        try await ContentReset.accept(reply, credential: credential, sent: contentGeneration)
        guard (response as? HTTPURLResponse)?.statusCode == 200, reply["success"] as? Bool == true,
              let result = reply["data"] as? [String: Any] else {
            throw HouseholdError((reply["error"] as? [String: Any])?["code"] as? String ?? L("The node could not complete this request."))
        }
        return result.mapValues(Self.value)
    }

    /// Listed CIDs go straight to Leither's range-capable gateway, without a ticket.
    func fileURL(_ path: String, area: String = "files", contentID: String = "") async throws -> URL? {
        if credential.transportMode == "leither", DriveClient.validSharedCID(contentID),
           let node = await resolver.current() {
            return node.appendingPathComponent("ipfs").appendingPathComponent(contentID)
        }
        // Accepted ingress may not have a CID yet. Keep that path signed.
        var url = URLComponents(); url.scheme = "lifedrive-household"; url.host = "file"
        url.queryItems = [URLQueryItem(name: "node", value: credential.nodeID), URLQueryItem(name: "user", value: credential.userID),
                          URLQueryItem(name: "path", value: path), URLQueryItem(name: "storage_area", value: area),
                          URLQueryItem(name: "content_id", value: contentID)]
        return url.url
    }

    func fileRange(_ path: String, start: Int64, count: Int64, area: String = "files", contentID: String = "") async throws -> Data {
        guard start >= 0, count > 0, start <= Int64.max - count else { throw HouseholdError(L("Invalid file range.")) }
        if credential.transportMode == "leither", DriveClient.validSharedCID(contentID) {
            guard let url = try await fileURL(path, area: area, contentID: contentID) else {
                throw HouseholdError(L("Your node could not be reached."))
            }
            var request = URLRequest(url: url)
            request.setValue("bytes=\(start)-\(start + count - 1)", forHTTPHeaderField: "Range")
            let readRequest = request
            let (data, response) = try await resolver.read(url) { address in
                var request = readRequest
                request.url = address
                return try await Self.reads.data(for: request)
            }
            let http = response as? HTTPURLResponse
            let range = http?.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/") ?? []
            guard http?.statusCode == 206, range.count == 2,
                  range[0] == "bytes \(start)-\(start + count - 1)",
                  let size = Int64(range[1]), size >= start + count, data.count == Int(count) else {
                throw HouseholdError(L("The node returned an incomplete or different file range."))
            }
            return data
        }
        var data = Data()
        while Int64(data.count) < count {
            try Task.checkCancellation()
            let amount = min(524_288, count - Int64(data.count))
            let result = try await call("file_read", ["path": path, "storage_area": area, "content_id": contentID,
                "start": String(start + Int64(data.count)), "count": String(amount)])
            let part: Data?
            if case .bytes(let bytes) = result["bytes"] { part = bytes }
            else { part = result["bytes"]?.stringValue.flatMap { Data(base64Encoded: $0) } }
            guard let part, part.count == Int(amount) else { throw HouseholdError(L("Incomplete file range.")) }
            data.append(part)
        }
        return data
    }

    /// Immutable chat payloads need one transfer, rather than a new HTTP range
    /// for every megabyte of an index containing thousands of avatars.
    func fileContents(_ path: String, size: Int64, area: String, contentID: String) async throws -> Data {
        guard size >= 0 else { throw HouseholdError(L("Invalid file range.")) }
        if size == 0 { return Data() }
        guard credential.transportMode == "leither", DriveClient.validSharedCID(contentID) else {
            return try await fileRange(path, start: 0, count: size, area: area, contentID: contentID)
        }
        guard let url = try await fileURL(path, area: area, contentID: contentID) else { throw URLError(.cannotFindHost) }
        let (data, response) = try await resolver.read(url) { address in
            try await Self.reads.data(for: URLRequest(url: address))
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200, Int64(data.count) == size else {
            throw HouseholdError(L("The node returned an incomplete or different file range."))
        }
        return data
    }

    private static func value(_ raw: Any) -> HproseValue {
        if let v = raw as? String { return .string(v) }
        if let v = raw as? NSNumber {
            if CFGetTypeID(v) == CFBooleanGetTypeID() { return .bool(v.boolValue) }
            return .int(v.int64Value)
        }
        if let v = raw as? [String: Any] { return .map(v.mapValues(value)) }
        if let v = raw as? [Any] { return .list(v.map(value)) }
        return .null
    }

    /// `waiting` reports the match code while this device sits in the approval
    /// queue, so the screen can show it and say what it is for.
    static func pair(data: Data, displayName requestedName: String, label: String, recoverySecret: String = "",
                     waiting: @MainActor @Sendable (String) -> Void = { _ in }) async throws -> DeviceIdentity {
        if let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any], raw["type"] as? String == "lifedrive-recovery" {
            return try await recover(data: data, secret: recoverySecret, label: label)
        }
        guard data.count < 65536, let invitation = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = invitation["type"] as? String,
              ["lifedrive-node-setup", "lifedrive-household-invite", "lifedrive-user-identity"].contains(kind),
              invitation["version"] as? Int == 1, invitation["app_id"] as? String == LifeDrive.appID,
              let node = invitation["node_id"] as? String, !node.isEmpty,
              let endpoint = invitation["endpoint"] as? String, let url = URL(string: endpoint),
              (invitation["transport"] as? String == "leither" || url.scheme == "https"), url.host != nil, url.user == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/",
              let fingerprint = invitation["certificate_sha256"] as? String,
              (invitation["transport"] as? String == "leither" || (fingerprint.count == 64 && fingerprint.allSatisfy({ $0.isHexDigit }))),
              let id = invitation["request_id"] as? String, let secret = invitation["secret"] as? String else {
            throw HouseholdError(L("This is not a valid node or user invitation."))
        }
        let displayName = kind == "lifedrive-household-invite" && requestedName == defaultPairingUserName
            ? generatedInvitedUserName() : requestedName
        let account = "pending-" + id
        var credential = HouseholdStore.load(account) ?? HouseholdCredential(
            endpoint: endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")), fingerprint: fingerprint.lowercased(),
            nodeID: node, userID: "", deviceID: "", driveMID: "", identityMID: "", label: label, displayName: displayName,
            administrator: false, manager: false, seed: Curve25519.Signing.PrivateKey().rawRepresentation)
        if let pinned = credential.transportKey, pinned != invitation["transport_key"] as? String {
            throw HouseholdError(L("Invitation node transport key changed."))
        }
        credential.transportMode = invitation["transport"] as? String
        credential.transportKey = invitation["transport_key"] as? String
        guard credential.nodeID == node, credential.fingerprint == fingerprint.lowercased() else { throw HouseholdError(L("Invitation identity changed.")) }
        try HouseholdStore.save(credential, account: account)
        let client = HouseholdClient(credential)
        let op = kind == "lifedrive-node-setup" ? "setup.claim" : kind == "lifedrive-household-invite" ? "member.accept" : "devices.request_binding"
        let values = ["request_id": id, "secret": secret, "display_name": displayName, "label": label, "platform": "ios"]
        var result = try await client.call(op, values)
        // Wait here for a device manager to approve, rather than telling the
        // person to paste the same invitation a second time: they had no way to
        // know when approval had happened, and the second paste had to land
        // before the invitation ran out. The manager's own list only reloads
        // when it is opened or pulled, so the waiting side is what polls.
        //
        // Bounded by the node's approval window, so a request nobody ever
        // approves ends with a sentence instead of a spinner.
        if kind == "lifedrive-user-identity", result["user_id"] == nil {
            let deadline = Date().addingTimeInterval(600)
            while result["user_id"] == nil {
                if let code = result["verification_code"]?.stringValue { await waiting(code) }
                guard Date() < deadline else {
                    throw HouseholdError(L("Nobody approved this device in time. Create a new invitation on a device you already use, then import it here."))
                }
                try await Task.sleep(for: .seconds(3))
                result = try await client.call("devices.binding_status", ["request_id": id])
            }
        }
        guard let user = result["user_id"]?.stringValue, let device = result["device_id"]?.stringValue,
              let drive = result["drive_mid"]?.stringValue, let identity = result["identity_mid"]?.stringValue else { throw HouseholdError(L("The node has not completed setup.")) }
        credential.userID = user; credential.deviceID = device; credential.driveMID = drive; credential.identityMID = identity
        credential.displayName = result["display_name"]?.stringValue ?? displayName
        credential.administrator = result["administrator"]?.boolValue ?? false
        credential.manager = result["manage_devices"]?.boolValue ?? false
        try HouseholdStore.save(credential)
        return credential.identity
    }

    private static func recover(data: Data, secret: String, label: String) async throws -> DeviceIdentity {
        guard !secret.isEmpty else { throw HouseholdError(L("Enter the recovery secret saved separately from this backup.")) }
        guard data.count < 2 * 1024 * 1024,
              let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any], raw["version"] as? Int == 1,
              let node = raw["node_id"] as? String, let user = raw["user_id"] as? String,
              let endpoint = raw["endpoint"] as? String, let url = URL(string: endpoint), (raw["transport"] as? String == "leither" || url.scheme == "https"),
              url.host != nil, url.user == nil, url.query == nil, url.fragment == nil,
              let fingerprint = raw["certificate_sha256"] as? String,
              (raw["transport"] as? String == "leither" || (fingerprint.count == 64 && fingerprint.allSatisfy({ $0.isHexDigit }))) else { throw HouseholdError(L("Invalid recovery backup.")) }
        let account = "recover-" + user
        var credential = HouseholdStore.load(account) ?? HouseholdCredential(endpoint: endpoint, fingerprint: fingerprint,
            nodeID: node, userID: user, deviceID: "", driveMID: "", identityMID: "", label: label, displayName: "",
            administrator: false, manager: true, seed: Curve25519.Signing.PrivateKey().rawRepresentation)
        credential.transportMode = raw["transport"] as? String
        credential.transportKey = raw["transport_key"] as? String
        guard credential.nodeID == node, credential.fingerprint == fingerprint else { throw HouseholdError(L("Recovery node changed.")) }
        try HouseholdStore.save(credential, account: account)
        let client = HouseholdClient(credential)
        let result: [String: HproseValue]
        if let current = try? await client.call("identity.get"), current["user_id"]?.stringValue == user {
            result = current
        } else {
            result = try await client.call("recovery.restore", ["file": String(decoding: data, as: UTF8.self),
                "recovery_secret": secret, "label": label, "platform": "ios"])
        }
        guard let device = result["device_id"]?.stringValue, let drive = result["drive_mid"]?.stringValue,
              let identity = result["identity_mid"]?.stringValue else { throw HouseholdError(L("Recovery has not completed.")) }
        credential.deviceID = device; credential.driveMID = drive; credential.identityMID = identity
        credential.displayName = result["display_name"]?.stringValue ?? ""
        credential.administrator = result["administrator"]?.boolValue ?? false
        try HouseholdStore.save(credential)
        return credential.identity
    }
}


private struct HouseholdEnvelope {
    let packet: String
    let key: SymmetricKey
    let aad: Data
    init(node: String, serverKey: String, proof: [String: String]) throws {
        let server = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Self.decode(serverKey))
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: server)
        let publicBytes = ephemeral.publicKey.rawRepresentation
        var salt = publicBytes; salt.append(server.rawRepresentation)
        aad = Data(node.utf8)
        let requestKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
            sharedInfo: Data("lifedrive-transport/v1:\(node):request".utf8), outputByteCount: 32)
        key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
            sharedInfo: Data("lifedrive-transport/v1:\(node):response".utf8), outputByteCount: 32)
        let box = try AES.GCM.seal(JSONSerialization.data(withJSONObject: proof), using: requestKey, authenticating: aad)
        var encrypted = box.ciphertext; encrypted.append(box.tag)
        packet = String(decoding: try JSONSerialization.data(withJSONObject: ["key": encodeBase64URL(publicBytes),
            "nonce": encodeBase64URL(box.nonce.withUnsafeBytes { Data($0) }), "data": encodeBase64URL(encrypted)]), as: UTF8.self)
    }
    func open(_ envelope: [String: HproseValue]) throws -> [String: Any] {
        guard let n = envelope["nonce"]?.stringValue, let value = envelope["data"]?.stringValue else { throw HouseholdError(L("Invalid node envelope.")) }
        let cipher = try Self.decode(value)
        guard cipher.count >= 16 else { throw HouseholdError(L("Invalid node envelope.")) }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: Self.decode(n)), ciphertext: cipher.dropLast(16), tag: cipher.suffix(16))
        let plain = try AES.GCM.open(box, using: key, authenticating: aad)
        guard let result = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else { throw HouseholdError(L("Invalid node reply.")) }
        return result
    }
    static func decode(_ value: String) throws -> Data {
        let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base + String(repeating: "=", count: (4-base.count%4)%4)) else { throw HouseholdError(L("Invalid node transport key.")) }
        return data
    }
}


/// How big a file is and what it is, remembered for a moment.
///
/// AVPlayer asks for a file in spans, and every span was asking the node the
/// same two questions first. That doubled the cost of a read: one request to
/// learn a size that had not changed since the span before it, then the request
/// for the bytes. A player working through a video sent dozens of them.
///
/// Kept briefly rather than indefinitely, because the key is a path and a path
/// can be given new contents. Long enough for the burst of spans that make up
/// one read, short enough that a replaced file is not described by its
/// predecessor for any length of time.
actor FileShapeCache {
    static let shared = FileShapeCache()
    private var known: [String: (shape: [String: HproseValue], at: Date)] = [:]
    private static let lifetime: TimeInterval = 30

    func shape(of path: String, from broker: HouseholdClient, area: String) async throws -> [String: HproseValue] {
        let key = HouseholdStore.cacheKey(area + ":" + path)
        if let held = known[key], Date().timeIntervalSince(held.at) < Self.lifetime { return held.shape }
        let shape = try await broker.call("file_get_info", ["path": path, "storage_area": area])
        known[key] = (shape, Date())
        if known.count > 64 {
            known = known.filter { Date().timeIntervalSince($0.value.at) < Self.lifetime }
        }
        return shape
    }
}

/// Adapts signed reads for pending ingress and non-Leither identity endpoints.
final class HouseholdFileProtocol: URLProtocol, @unchecked Sendable {
    private var work: Task<Void, Never>?
    override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "lifedrive-household" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        work = Task { [weak self] in
            guard let self else { return }
            do {
                guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      let credential = HouseholdStore.load(),
                      parts.queryItems?.first(where: { $0.name == "node" })?.value == credential.nodeID,
                      parts.queryItems?.first(where: { $0.name == "user" })?.value == credential.userID,
                      let path = parts.queryItems?.first(where: { $0.name == "path" })?.value else { throw HouseholdError(L("This file belongs to another identity.")) }
                let area = parts.queryItems?.first(where: { $0.name == "storage_area" })?.value ?? "files"
                guard area == "files" || area == "backups" else { throw HouseholdError(L("Unknown storage area.")) }
                let broker = HouseholdClient(credential)
                let info = try await FileShapeCache.shared.shape(of: path, from: broker, area: area)
                guard let size = info["plaintext_size"]?.intValue, size >= 0 else { throw HouseholdError(L("Invalid file size.")) }
                var start: Int64 = 0, end = size - 1, status = 200
                if let range = request.value(forHTTPHeaderField: "Range") {
                    guard range.hasPrefix("bytes=") else { throw HouseholdError(L("Unsupported file range.")) }
                    let pair = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
                    guard pair.count == 2, let offset = Int64(pair[0]), offset >= 0, offset < size else { throw HouseholdError(L("Invalid file range.")) }
                    start = offset
                    if !pair[1].isEmpty { guard let limit = Int64(pair[1]), limit >= offset else { throw HouseholdError(L("Invalid file range.")) }; end = min(limit, end) }
                    status = 206
                }
                var headers = ["Content-Type": info["media_type"]?.stringValue ?? "application/octet-stream",
                               "Content-Length": String(max(0, end-start+1)), "Accept-Ranges": "bytes"]
                if status == 206 { headers["Content-Range"] = "bytes \(start)-\(end)/\(size)" }
                guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { throw HouseholdError(L("Invalid file response.")) }
                try Task.checkCancellation()
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if request.httpMethod != "HEAD", end >= start {
                    let contentID = parts.queryItems?.first(where: { $0.name == "content_id" })?.value ?? ""
                    var offset = start
                    // Forward signed reads as they arrive so the download can report progress.
                    while offset <= end {
                        try Task.checkCancellation()
                        let count = min(524_288, end - offset + 1)
                        let bytes = try await broker.fileRange(path, start: offset, count: count, area: area, contentID: contentID)
                        try Task.checkCancellation()
                        client?.urlProtocol(self, didLoad: bytes)
                        offset += count
                    }
                }
                client?.urlProtocolDidFinishLoading(self)
            } catch is CancellationError { } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
    }
    override func stopLoading() { work?.cancel(); work = nil }
}


/// Generations fence metadata and requests, never the user's local file bytes.
enum ContentReset {
    static func key(_ credential: HouseholdCredential) -> String {
        "lifedrive.content-generation.\(credential.nodeID).\(credential.userID).\(credential.driveMID)"
    }
    static func generation(_ credential: HouseholdCredential) -> UInt64 {
        UInt64(UserDefaults.standard.string(forKey: key(credential)) ?? "0") ?? 0
    }
    static func mode(_ credential: HouseholdCredential) -> String {
        UserDefaults.standard.string(forKey: key(credential) + ".mode") ?? "rebuild"
    }
    @MainActor static var changed: ((HouseholdCredential, String) -> Void)?
    @MainActor static func accept(_ reply: [String: Any], credential: HouseholdCredential, sent: UInt64) throws {
        // Replies that carry no generation (refusals before the device is
        // identified, such as a revoked device) are not fenced; their own
        // error is what the caller must see.
        guard !credential.userID.isEmpty, let raw = reply["content_generation"] as? String else { return }
        guard let received = UInt64(raw) else { throw HouseholdError(L("Invalid drive generation.")) }
        let current = generation(credential)
        if received > current {
            let mode = reply["content_reset_mode"] as? String ?? "rebuild"
            // Metadata records carry their generation too, so a crash between
            // this write and UI reconciliation cannot resurrect a stale cache.
            UserDefaults.standard.set(mode, forKey: key(credential) + ".mode")
            UserDefaults.standard.set(String(received), forKey: key(credential))
            changed?(credential, mode)
            throw CancellationError()
        }
        guard received == current, sent == current else { throw CancellationError() }
    }
}
