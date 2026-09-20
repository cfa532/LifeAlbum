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
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw HouseholdError("Could not save this device identity.") }
        } else if status != errSecSuccess { throw HouseholdError("Could not update this device identity.") }
    }
    static func forget() { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary) }

    static func cacheKey(_ value: String) -> String {
        let scope = load().map { "\($0.nodeID):\($0.userID):\($0.driveMID)" } ?? "legacy"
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
        resolver = NodeEndpoint(nodeID: credential.nodeID)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.httpCookieStorage = nil
        transport = URLSession(configuration: config, delegate: HouseholdTLS(credential.fingerprint), delegateQueue: nil)
    }

    func call(_ op: String, _ values: [String: String] = [:], chunk: Data? = nil) async throws -> [String: HproseValue] {

        guard credential.userID.isEmpty || contentGeneration == ContentReset.generation(credential) else { throw CancellationError() }
        var values = values
        values["content_generation"] = String(contentGeneration)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: credential.seed)
        var body: [String: Any] = ["op": op, "node_id": credential.nodeID,
                                  "time": Int(Date().timeIntervalSince1970), "nonce": UUID().uuidString,
                                  "values": values]
        if let chunk { body["chunk"] = chunk.base64EncodedString() }
        let bytes = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        var signed = Data("lifedrive-request/v1\n".utf8); signed.append(bytes)
        if credential.transportMode == "leither" {
            guard let node = await resolver.current() else {
                // The resolver returns nothing for a cancelled task as well as
                // for a node it cannot find, and cancellation is the ordinary
                // consequence of leaving a screen -- SwiftUI cancels its .task.
                // Reporting that as an unreachable node is what put "Your node
                // could not be reached" on My devices every time it opened,
                // while a pull to refresh, which nothing cancels, worked.
                try Task.checkCancellation()
                throw HouseholdError("Your node could not be reached.", isConnectionFailure: true)
            }
            do {
                guard let serverKey = credential.transportKey else { throw HouseholdError("Missing node transport key.") }
                let sealed = try HouseholdEnvelope(node: credential.nodeID, serverKey: serverKey, proof: [
                    "body": String(decoding: bytes, as: UTF8.self), "device_key": encodeBase64URL(key.publicKey.rawRepresentation),
                    "signature": encodeBase64URL(try key.signature(for: signed))])
                let envelope = try await HproseClient(endpoint: node, timeout: 60).runMApp("household_request", request: ["packet": sealed.packet])
                let result = try sealed.open(envelope)
                try await ContentReset.accept(result, credential: credential, sent: contentGeneration)
                guard result["success"] as? Bool == true, let data = result["data"] as? [String: Any] else {
                    throw HouseholdError((result["error"] as? [String: Any])?["code"] as? String ?? "The node refused this request.")
                }
                var decoded = data.mapValues(Self.value)
                if let encoded = data["bytes"] as? String, let bytes = Data(base64Encoded: encoded) { decoded["bytes"] = .bytes(bytes) }
                return decoded
            } catch is CancellationError {
                throw CancellationError()
            } catch HproseError.transport(let message) {
                try Task.checkCancellation()
                let identity = try? await HproseClient(endpoint: node, timeout: 4)
                    .invoke("GetVar", [.string(""), .string("hostid")])
                try Task.checkCancellation()
                if identity?.stringValue == credential.nodeID {
                    throw HouseholdError("Your node is reachable, but LifeDrive did not respond. Try again shortly.", isConnectionFailure: true)
                }
                await resolver.retire()
                throw HouseholdError("Your LifeDrive did not respond. Check that the node is reachable and try again. \(message)", isConnectionFailure: true)
            }
        }
        guard let url = URL(string: credential.endpoint + "/v1/request"), url.scheme == "https" else { throw HouseholdError("A secure node address is required.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"; request.httpBody = bytes
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(encodeBase64URL(key.publicKey.rawRepresentation), forHTTPHeaderField: "X-LifeDrive-Key")
        request.setValue(encodeBase64URL(try key.signature(for: signed)), forHTTPHeaderField: "X-LifeDrive-Signature")
        let (data, response) = try await transport.data(for: request)
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw HouseholdError("The node returned an unreadable reply.") }
        try await ContentReset.accept(reply, credential: credential, sent: contentGeneration)
        guard (response as? HTTPURLResponse)?.statusCode == 200, reply["success"] as? Bool == true,
              let result = reply["data"] as? [String: Any] else {
            throw HouseholdError((reply["error"] as? [String: Any])?["code"] as? String ?? "The node could not complete this request.")
        }
        return result.mapValues(Self.value)
    }

    func fileURL(_ path: String, area: String = "files") async throws -> URL? {
        if credential.transportMode == "leither" {
            var url = URLComponents(); url.scheme = "lifedrive-household"; url.host = "file"
            url.queryItems = [URLQueryItem(name: "node", value: credential.nodeID), URLQueryItem(name: "user", value: credential.userID),
                              URLQueryItem(name: "path", value: path), URLQueryItem(name: "storage_area", value: area)]
            return url.url
        }
        let result = try await call("file.ticket", ["path": path, "storage_area": area])
        if let url = result["url"]?.stringValue { return URL(string: url) }
        guard let token = result["ticket"]?.stringValue, let node = await resolver.current(),
              var url = URLComponents(string: node.absoluteString + "/entry") else { return nil }
        url.queryItems = [URLQueryItem(name: "aid", value: LifeDrive.appID), URLQueryItem(name: "ver", value: "last"),
                          URLQueryItem(name: "entry", value: "household_file"), URLQueryItem(name: "ticket", value: token)]
        return url.url
    }

    /// One span of a file, in one request.
    ///
    /// This used to be `file_read` over the encrypted envelope, once per 512KB.
    /// Each of those is a `household_request`, and each `household_request`
    /// occupies Leither's interpreter for its whole duration, so a video pulled
    /// hundreds of interpreter entries and starved every other screen -- My
    /// devices timed out behind a screen of thumbnails. The ticket route serves
    /// the same bytes over ordinary HTTP with a Range, so a span costs one entry
    /// however large it is.
    ///
    /// The ticket stays inside this call. It is minted per span and never
    /// reaches AVPlayer, so there is still no five-minute bearer URL held open
    /// for a long video, and the node still authorizes every span.
    func fileRange(_ path: String, start: Int64, count: Int64, area: String = "files") async throws -> Data {
        do {
            return try await readRange(path, start: start, count: count, area: area, fresh: false)
        } catch is HouseholdError {
            // A ticket the node no longer honours: mint one and read again.
            return try await readRange(path, start: start, count: count, area: area, fresh: true)
        }
    }

    /// Asks the node for a ticket and builds the address its bytes are read from.
    func ticketAddress(of path: String, area: String) async throws -> URL {
        let issued = try await call("file.ticket", ["path": path, "storage_area": area])
        guard let token = issued["ticket"]?.stringValue, let node = await resolver.current(),
              var components = URLComponents(string: node.absoluteString + "/entry") else {
            throw HouseholdError("Your node could not be reached.")
        }
        components.queryItems = [URLQueryItem(name: "aid", value: LifeDrive.appID),
                                 URLQueryItem(name: "ver", value: "last"),
                                 URLQueryItem(name: "entry", value: "household_file"),
                                 URLQueryItem(name: "ticket", value: token)]
        guard let url = components.url else { throw HouseholdError("Your node could not be reached.") }
        return url
    }

    private func readRange(_ path: String, start: Int64, count: Int64, area: String, fresh: Bool) async throws -> Data {
        let url = try await FileTicketCache.shared.address(of: path, area: area, from: self, fresh: fresh)
        var request = URLRequest(url: url)
        request.setValue("bytes=\(start)-\(start + count - 1)", forHTTPHeaderField: "Range")
        request.timeoutInterval = 60
        // The ticket makes every one of these URLs unique already, which is the
        // usual reason for putting a timestamp on a MiMei URL. Said outright
        // anyway: a cache that returned the wrong span here would corrupt a
        // video rather than merely serve something stale, and the entry answers
        // 200 to a Range, which is exactly the shape a cache mishandles.
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // One session for every span, so a film does not pay for a fresh
        // connection each megabyte.
        let (data, response) = try await Self.reads.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            if !fresh { await FileTicketCache.shared.forget(path: path, area: area) }
            throw HouseholdError("This file could not be read.")
        }
        // The entry writes a body and cannot set a status or Content-Range, so
        // the length asked for is the only check that the right span came back.
        guard data.count == Int(count) else { throw HouseholdError("Incomplete file range.") }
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
    static func pair(data: Data, displayName: String, label: String, recoverySecret: String = "",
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
            throw HouseholdError("This is not a valid node or user invitation.")
        }
        let account = "pending-" + id
        var credential = HouseholdStore.load(account) ?? HouseholdCredential(
            endpoint: endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")), fingerprint: fingerprint.lowercased(),
            nodeID: node, userID: "", deviceID: "", driveMID: "", identityMID: "", label: label, displayName: displayName,
            administrator: false, manager: false, seed: Curve25519.Signing.PrivateKey().rawRepresentation)
        if let pinned = credential.transportKey, pinned != invitation["transport_key"] as? String {
            throw HouseholdError("Invitation node transport key changed.")
        }
        credential.transportMode = invitation["transport"] as? String
        credential.transportKey = invitation["transport_key"] as? String
        guard credential.nodeID == node, credential.fingerprint == fingerprint.lowercased() else { throw HouseholdError("Invitation identity changed.") }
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
                    throw HouseholdError("Nobody approved this device in time. Create a new invitation on a device you already use, then import it here.")
                }
                try await Task.sleep(for: .seconds(3))
                result = try await client.call("devices.binding_status", ["request_id": id])
            }
        }
        guard let user = result["user_id"]?.stringValue, let device = result["device_id"]?.stringValue,
              let drive = result["drive_mid"]?.stringValue, let identity = result["identity_mid"]?.stringValue else { throw HouseholdError("The node has not completed setup.") }
        credential.userID = user; credential.deviceID = device; credential.driveMID = drive; credential.identityMID = identity
        credential.displayName = result["display_name"]?.stringValue ?? displayName
        credential.administrator = result["administrator"]?.boolValue ?? false
        credential.manager = result["manage_devices"]?.boolValue ?? false
        try HouseholdStore.save(credential)
        return credential.identity
    }

    private static func recover(data: Data, secret: String, label: String) async throws -> DeviceIdentity {
        guard !secret.isEmpty else { throw HouseholdError("Enter the recovery secret saved separately from this backup.") }
        guard data.count < 2 * 1024 * 1024,
              let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any], raw["version"] as? Int == 1,
              let node = raw["node_id"] as? String, let user = raw["user_id"] as? String,
              let endpoint = raw["endpoint"] as? String, let url = URL(string: endpoint), (raw["transport"] as? String == "leither" || url.scheme == "https"),
              url.host != nil, url.user == nil, url.query == nil, url.fragment == nil,
              let fingerprint = raw["certificate_sha256"] as? String,
              (raw["transport"] as? String == "leither" || (fingerprint.count == 64 && fingerprint.allSatisfy({ $0.isHexDigit }))) else { throw HouseholdError("Invalid recovery backup.") }
        let account = "recover-" + user
        var credential = HouseholdStore.load(account) ?? HouseholdCredential(endpoint: endpoint, fingerprint: fingerprint,
            nodeID: node, userID: user, deviceID: "", driveMID: "", identityMID: "", label: label, displayName: "",
            administrator: false, manager: true, seed: Curve25519.Signing.PrivateKey().rawRepresentation)
        credential.transportMode = raw["transport"] as? String
        credential.transportKey = raw["transport_key"] as? String
        guard credential.nodeID == node, credential.fingerprint == fingerprint else { throw HouseholdError("Recovery node changed.") }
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
              let identity = result["identity_mid"]?.stringValue else { throw HouseholdError("Recovery has not completed.") }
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
        guard let n = envelope["nonce"]?.stringValue, let value = envelope["data"]?.stringValue else { throw HouseholdError("Invalid node envelope.") }
        let cipher = try Self.decode(value)
        guard cipher.count >= 16 else { throw HouseholdError("Invalid node envelope.") }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: Self.decode(n)), ciphertext: cipher.dropLast(16), tag: cipher.suffix(16))
        let plain = try AES.GCM.open(box, using: key, authenticating: aad)
        guard let result = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else { throw HouseholdError("Invalid node reply.") }
        return result
    }
    static func decode(_ value: String) throws -> Data {
        let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base + String(repeating: "=", count: (4-base.count%4)%4)) else { throw HouseholdError("Invalid node transport key.") }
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

/// One ticket per file rather than one per range, as the Android client
/// already does. A ticket is a signed request, and every signed request makes
/// the node fsync its nonce journal -- about 50 ms on an ordinary disk -- so
/// minting one per megabyte cost a video more than reading its bytes did.
///
/// The node still checks the account, the device and the drive generation on
/// every range it serves, so revoking a device still stops playback; what a
/// reused ticket gives up is proof of the device key on each range, for the
/// four minutes it is held.
actor FileTicketCache {
    static let shared = FileTicketCache()
    private var held: [String: (url: URL, at: Date)] = [:]
    private static let lifetime: TimeInterval = 240

    func address(of path: String, area: String, from broker: HouseholdClient, fresh: Bool) async throws -> URL {
        let key = HouseholdStore.cacheKey(area + ":" + path)
        if !fresh, let known = held[key], Date().timeIntervalSince(known.at) < Self.lifetime { return known.url }
        let url = try await broker.ticketAddress(of: path, area: area)
        held[key] = (url, Date())
        if held.count > 64 {
            held = held.filter { Date().timeIntervalSince($0.value.at) < Self.lifetime }
        }
        return url
    }

    func forget(path: String, area: String) {
        held[HouseholdStore.cacheKey(area + ":" + path)] = nil
    }
}

/// Adapts authenticated, bounded file reads to the existing cache and AVPlayer
/// loader. A fresh proof accompanies every range; no five-minute bearer URL is
/// kept for a long video, and revocation is checked between chunks.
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
                      let path = parts.queryItems?.first(where: { $0.name == "path" })?.value else { throw HouseholdError("This file belongs to another identity.") }
                let area = parts.queryItems?.first(where: { $0.name == "storage_area" })?.value ?? "files"
                guard area == "files" || area == "backups" else { throw HouseholdError("Unknown storage area.") }
                let broker = HouseholdClient(credential)
                let info = try await FileShapeCache.shared.shape(of: path, from: broker, area: area)
                guard let size = info["plaintext_size"]?.intValue, size >= 0 else { throw HouseholdError("Invalid file size.") }
                var start: Int64 = 0, end = size - 1, status = 200
                if let range = request.value(forHTTPHeaderField: "Range") {
                    guard range.hasPrefix("bytes=") else { throw HouseholdError("Unsupported file range.") }
                    let pair = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
                    guard pair.count == 2, let offset = Int64(pair[0]), offset >= 0, offset < size else { throw HouseholdError("Invalid file range.") }
                    start = offset
                    if !pair[1].isEmpty { guard let limit = Int64(pair[1]), limit >= offset else { throw HouseholdError("Invalid file range.") }; end = min(limit, end) }
                    status = 206
                }
                var headers = ["Content-Type": info["media_type"]?.stringValue ?? "application/octet-stream",
                               "Content-Length": String(max(0, end-start+1)), "Accept-Ranges": "bytes"]
                if status == 206 { headers["Content-Range"] = "bytes \(start)-\(end)/\(size)" }
                guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { throw HouseholdError("Invalid file response.") }
                try Task.checkCancellation()
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if request.httpMethod != "HEAD", end >= start {
                    try Task.checkCancellation()
                    let bytes = try await broker.fileRange(path, start: start, count: end-start+1, area: area)
                    try Task.checkCancellation(); client?.urlProtocol(self, didLoad: bytes)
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
        guard let received = UInt64(raw) else { throw HouseholdError("Invalid drive generation.") }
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
