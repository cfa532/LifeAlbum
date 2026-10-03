import CryptoKit
import Foundation

// Metadata is signed by the enrolled device. The host obtains the origin over
// the existing node-authenticated connection before enabling this extension.
// Redirects are never followed with either device proofs or upload permits.
final class PhotoBackupAPI: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let configuration: PhotoBackupConfiguration
    let access: PhotoBackupAccess
    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    init(configuration: PhotoBackupConfiguration, access: PhotoBackupAccess) {
        self.configuration = configuration; self.access = access
    }
    func close() { session.invalidateAndCancel() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func call(_ operation: String, values: [String: String]) async throws -> [String: Any] {
        try PhotoBackupStore.require(configuration)
        guard configuration.nodeID == access.nodeID else { throw CancellationError() }
        var values = values
        values["epoch"] = configuration.epoch
        values["content_generation"] = String(configuration.generation)
        let body: [String: Any] = ["op": operation, "node_id": access.nodeID,
            "time": Int(Date().timeIntervalSince1970), "nonce": UUID().uuidString, "values": values]
        let bytes = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: access.seed)
        var signed = Data("lifedrive-request/v1\n".utf8); signed.append(bytes)
        let origin = try PhotoBackupStore.uploadOrigin(configuration.origin)
        var request = URLRequest(url: origin.appendingPathComponent("v1/photo-control"))
        request.httpMethod = "POST"; request.httpBody = bytes; request.timeoutInterval = 15
        request.allowsCellularAccess = !configuration.wifiOnly
        request.allowsExpensiveNetworkAccess = !configuration.wifiOnly
        request.allowsConstrainedNetworkAccess = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.base64(key.publicKey.rawRepresentation), forHTTPHeaderField: "X-LifeDrive-Key")
        request.setValue(Self.base64(try key.signature(for: signed)), forHTTPHeaderField: "X-LifeDrive-Signature")
        let (data, response) = try await session.data(for: request)
        try PhotoBackupStore.require(configuration)
        guard data.count <= 65536, let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (response as? HTTPURLResponse)?.statusCode == 200, reply["success"] as? Bool == true,
              reply["content_generation"] as? String == String(configuration.generation),
              let result = reply["data"] as? [String: Any] else {
            throw PhotoBackupFailure.unavailable(L("The node did not confirm this photo backup request."))
        }
        return result
    }

    func destination(for resource: PhotoBackupResource) async throws -> URLRequest {
        let result = try await call("photos.prepare", values: resource.values)
        let origin = try PhotoBackupStore.uploadOrigin(configuration.origin)
        guard let address = result["url"] as? String, let url = URL(string: address),
              url.scheme == "https", url.host == origin.host,
              (url.port ?? 443) == (origin.port ?? 443), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, url.path.hasPrefix("/v1/photo-upload/"),
              let token = result["token"] as? String else {
            throw PhotoBackupFailure.unavailable(L("The node returned an unexpected photo upload address."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.allowsCellularAccess = !configuration.wifiOnly
        request.allowsExpensiveNetworkAccess = !configuration.wifiOnly
        request.allowsConstrainedNetworkAccess = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(resource.id, forHTTPHeaderField: "X-LifeDrive-Resource")
        request.setValue(configuration.epoch, forHTTPHeaderField: "X-LifeDrive-Scope")
        return request
    }

    func receipt(for resource: PhotoBackupResource) async throws -> PhotoBackupReceipt {
        let result = try await call("photos.receipt", values: ["resource": resource.id])
        guard let object = result["object"] as? [String: Any], let path = object["path"] as? String,
              ["staged", "committed"].contains((result["storage_state"] ?? object["storage_state"]) as? String ?? "") else {
            throw PhotoBackupFailure.unavailable(L("The node has not saved this photo yet."))
        }
        return PhotoBackupReceipt(revision: resource.revision, path: path)
    }

    private static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
