import Foundation

/// Public locators contain no identity, author session, or private drive MID.
struct SharedFileLink: Identifiable, Equatable, Sendable {
    let url: URL
    let nodeID: String
    let token: String?
    let cid: String?
    let name: String
    var id: String { url.absoluteString }

    init?(url input: URL) {
        var url = input
        if url.scheme?.lowercased() == "lifedrive" {
            guard ["share", "ipfs"].contains(url.host ?? ""), url.user == nil,
                  url.password == nil, url.port == nil,
                  var canonical = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            canonical.path = "/" + (url.host ?? "") + canonical.path
            canonical.host = "lepan.org"
            canonical.scheme = "https"
            guard let https = canonical.url else { return nil }
            url = https
        }
        guard url.scheme?.lowercased() == "https", ["lepan.org", "ledrive.org"].contains(url.host?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = url.path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 3, path[0].isEmpty else { return nil }
        let query = parts.queryItems ?? []
        guard query.filter({ $0.name == "n" }).count <= 1 else { return nil }
        let node = query.first(where: { $0.name == "n" })?.value ?? ""
        guard node.isEmpty || (node.count == 27 && Self.urlToken(node)) else { return nil }
        let value = String(path[2])
        if path[1] == "share", !node.isEmpty, (22...64).contains(value.count), Self.urlToken(value) {
            token = value; cid = nil
        } else if path[1] == "ipfs", Self.validCID(value) {
            token = nil; cid = value
        } else { return nil }
        self.url = url
        nodeID = node
        let supplied = query.first(where: { $0.name == "name" })?.value ?? ""
        name = supplied.isEmpty ? value : String(supplied.prefix(255))
    }

    private static func urlToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func validCID(_ cid: String) -> Bool { DriveClient.validSharedCID(cid) }

    static func shareURL(token: String, nodeID: String) -> URL {
        var url = URLComponents(string: "https://lepan.org")!
        url.path = "/share/" + token
        url.queryItems = [URLQueryItem(name: "n", value: nodeID)]
        return url.url!
    }

    /// The node's web client, where a visitor sends files over an upload link.
    static func browserURL(token: String, nodeID: String) -> URL {
        var url = URLComponents(string: "http://drive.lepan.org/")!
        url.queryItems = [URLQueryItem(name: "n", value: nodeID)]
        url.fragment = "share=" + token
        return url.url!
    }

    static func ipfsURL(cid: String, name: String, nodeID: String) -> URL {
        var url = URLComponents(string: "https://lepan.org")!
        url.path = "/ipfs/" + cid
        url.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "n", value: nodeID)]
        return url.url!
    }

    func resolve(password: String) async throws -> ReceivedSharedFile {
        // A CID is already sufficient to pin. Do not wait for its provider.
        if let cid {
            return ReceivedSharedFile(name: name, url: nil, cid: cid, isFolder: false, isUploadLink: false)
        }
        guard let token else { throw HouseholdError(L("Invalid share link.")) }
        let endpoint = NodeEndpoint.of(nodeID)
        // Opening again as the same viewer is the same opening, so a lost connection is retried.
        do {
            return try await NodeConnection.shared.request(node: nodeID, replayable: true) {
                try await endpoint.attempt { try await open(token, password: password, on: $0) }
            }
        } catch where NodeConnection.connectionFailure(error) {
            throw HouseholdError(L("The sender’s node could not be reached."))
        }
    }

    private func open(_ token: String, password: String, on node: URL) async throws -> ReceivedSharedFile {
        // Resolve on the sender's node without using the recipient's credentials.
        let record = try await HproseClient(endpoint: node).runMApp("share_open", request: [
            "token": token, "viewer": viewerToken(),
            "password_hash": password.isEmpty ? "" : DriveClient.passwordDigest(token: token, password: password),
        ])
        // An upload link names no file. Sending is done in the browser, which
        // carries the visitor's password to each chunk; this app has no upload
        // form for somebody else's link.
        if record["share"]?.mapValue?["kind"]?.stringValue == "upload" {
            return ReceivedSharedFile(name: record["name"]?.stringValue ?? L("Upload link"),
                url: Self.browserURL(token: token, nodeID: nodeID), cid: nil, isFolder: false, isUploadLink: true)
        }
        let sharedName = record["name"]?.stringValue ?? name
        let folder = record["share"]?.mapValue?["kind"]?.stringValue == "folder"
        if record["share"]?.mapValue?["source"]?.stringValue == "network" {
            return ReceivedSharedFile(name: sharedName, url: nil, cid: nil, isFolder: folder, isUploadLink: false,
                media: SharedMediaClient(endpoint: node, token: token, password: password, name: sharedName, folder: folder, network: true, root: nil))
        }
        guard let mid = record["share_mid"]?.stringValue, mid.count == 27, Self.urlToken(mid),
              let name = record["name"]?.stringValue, !name.isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains("\\") else {
            throw HouseholdError(L("This share no longer contains an available file."))
        }
        var cid = (record["content_id"]?.stringValue).flatMap { Self.validCID($0) ? $0 : nil }
        if cid == nil {
            // Older nodes return only the isolated share MiMei. Ask that node
            // for the immutable item's CID after its password/expiry checks.
            let stat = try? await HproseClient(endpoint: node).invoke("FilesStat", [
                .string(""), .string("mm://" + mid + ":last/" + name),
            ])
            let hash = stat?["Hash"]?.stringValue ?? stat?["hash"]?.stringValue
            cid = hash.flatMap { Self.validCID($0) ? $0 : nil }
        }
        return ReceivedSharedFile(name: name,
            url: node.appendingPathComponent("mm").appendingPathComponent(mid + ":last").appendingPathComponent(name),
            cid: cid, isFolder: folder, isUploadLink: false,
            media: SharedMediaClient(endpoint: node, token: token, password: password, name: name, folder: folder, network: false,
                root: node.appendingPathComponent("mm").appendingPathComponent(mid + ":last").appendingPathComponent(name)))
    }
}

struct ReceivedSharedFile: Sendable {
    let name: String
    let url: URL?
    let cid: String?
    let isFolder: Bool
    let isUploadLink: Bool
    var media: SharedMediaClient? = nil
}
