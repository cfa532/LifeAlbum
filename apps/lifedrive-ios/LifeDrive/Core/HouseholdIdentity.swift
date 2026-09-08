import CryptoKit
import Foundation
import Security

struct HouseholdCredential: Codable, Sendable, Equatable {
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
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw HouseholdError("Could not save this device identity.") }
        } else if status != errSecSuccess { throw HouseholdError("Could not update this device identity.") }
    }
    static func forget() { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary) }

    static func cacheKey(_ value: String) -> String {
        let scope = load().map { "\($0.nodeID):\($0.userID):\($0.driveMID)" } ?? "legacy"
        return SHA256.hash(data: Data("\(scope):\(value)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func transport(for url: URL) -> URLSession {
        guard let credential = load(), let origin = URL(string: credential.endpoint),
              url.scheme == "https", url.host == origin.host, url.port == origin.port else { return .shared }
        return URLSession(configuration: .ephemeral, delegate: HouseholdTLS(credential.fingerprint), delegateQueue: nil)
    }
}

struct HouseholdError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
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
    let credential: HouseholdCredential
    private let transport: URLSession
    init(_ credential: HouseholdCredential) {
        self.credential = credential
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.httpCookieStorage = nil
        transport = URLSession(configuration: config, delegate: HouseholdTLS(credential.fingerprint), delegateQueue: nil)
    }

    func call(_ op: String, _ values: [String: String] = [:], chunk: Data? = nil) async throws -> [String: HproseValue] {
        guard let url = URL(string: credential.endpoint + "/v1/request"), url.scheme == "https" else { throw HouseholdError("A secure node address is required.") }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: credential.seed)
        var body: [String: Any] = ["op": op, "node_id": credential.nodeID,
                                  "time": Int(Date().timeIntervalSince1970), "nonce": UUID().uuidString,
                                  "values": values]
        if let chunk { body["chunk"] = chunk.base64EncodedString() }
        let bytes = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        var signed = Data("lifedrive-request/v1\n".utf8); signed.append(bytes)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"; request.httpBody = bytes
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(encodeBase64URL(key.publicKey.rawRepresentation), forHTTPHeaderField: "X-LifeDrive-Key")
        request.setValue(encodeBase64URL(try key.signature(for: signed)), forHTTPHeaderField: "X-LifeDrive-Signature")
        let (data, response) = try await transport.data(for: request)
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw HouseholdError("The node returned an unreadable reply.") }
        guard (response as? HTTPURLResponse)?.statusCode == 200, reply["success"] as? Bool == true,
              let result = reply["data"] as? [String: Any] else {
            throw HouseholdError((reply["error"] as? [String: Any])?["code"] as? String ?? "The node could not complete this request.")
        }
        return result.mapValues(Self.value)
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

    static func pair(data: Data, displayName: String, label: String, recoverySecret: String = "") async throws -> DeviceIdentity {
        if let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any], raw["type"] as? String == "lifedrive-recovery" {
            return try await recover(data: data, secret: recoverySecret, label: label)
        }
        guard data.count < 65536, let invitation = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = invitation["type"] as? String,
              ["lifedrive-node-setup", "lifedrive-household-invite", "lifedrive-user-identity"].contains(kind),
              invitation["version"] as? Int == 1, invitation["app_id"] as? String == LifeDrive.appID,
              let node = invitation["node_id"] as? String, !node.isEmpty,
              let endpoint = invitation["endpoint"] as? String, let url = URL(string: endpoint),
              url.scheme == "https", url.host != nil, url.user == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/",
              let fingerprint = invitation["certificate_sha256"] as? String,
              fingerprint.count == 64, fingerprint.allSatisfy({ $0.isHexDigit }),
              let id = invitation["request_id"] as? String, let secret = invitation["secret"] as? String else {
            throw HouseholdError("This is not a valid node or user invitation.")
        }
        let account = "pending-" + id
        var credential = HouseholdStore.load(account) ?? HouseholdCredential(
            endpoint: endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")), fingerprint: fingerprint.lowercased(),
            nodeID: node, userID: "", deviceID: "", driveMID: "", identityMID: "", label: label, displayName: displayName,
            administrator: false, manager: false, seed: Curve25519.Signing.PrivateKey().rawRepresentation)
        guard credential.nodeID == node, credential.fingerprint == fingerprint.lowercased() else { throw HouseholdError("Invitation identity changed.") }
        try HouseholdStore.save(credential, account: account)
        let client = HouseholdClient(credential)
        let op = kind == "lifedrive-node-setup" ? "setup.claim" : kind == "lifedrive-household-invite" ? "member.accept" : "devices.request_binding"
        let values = ["request_id": id, "secret": secret, "display_name": displayName, "label": label, "platform": "ios"]
        var result = try await client.call(op, values)
        if kind == "lifedrive-user-identity", result["user_id"] == nil {
            result = try await client.call("devices.binding_status", ["request_id": id])
            guard result["user_id"] != nil else {
                throw HouseholdError("Approve this phone on an existing device. Match code \(result["verification_code"]?.stringValue ?? ""), then paste this invitation again to continue.")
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
              let endpoint = raw["endpoint"] as? String, let url = URL(string: endpoint), url.scheme == "https",
              url.host != nil, url.user == nil, url.query == nil, url.fragment == nil,
              let fingerprint = raw["certificate_sha256"] as? String, fingerprint.count == 64,
              fingerprint.allSatisfy({ $0.isHexDigit }) else { throw HouseholdError("Invalid recovery backup.") }
        let account = "recover-" + user
        var credential = HouseholdStore.load(account) ?? HouseholdCredential(endpoint: endpoint, fingerprint: fingerprint,
            nodeID: node, userID: user, deviceID: "", driveMID: "", identityMID: "", label: label, displayName: "",
            administrator: false, manager: true, seed: Curve25519.Signing.PrivateKey().rawRepresentation)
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
