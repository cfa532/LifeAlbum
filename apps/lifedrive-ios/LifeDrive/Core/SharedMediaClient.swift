import Foundation

/// A visitor reads with the sender's share token, never the recipient's device identity.
struct SharedMediaClient: Sendable {
    let endpoint: URL
    let token: String
    let password: String
    let name: String
    let folder: Bool
    let network: Bool
    let root: URL?
    let scope = "share-" + UUID().uuidString

    /// Every share operation only reads, so it may go again after the app was away.
    func call(_ op: String, _ extra: [String: String] = [:]) async throws -> [String: HproseValue] {
        try await NodeConnection.shared.resumingAcrossBackground { try await callOnce(op, extra) }
    }
    private func callOnce(_ op: String, _ extra: [String: String]) async throws -> [String: HproseValue] {
        var values = extra
        values["op"] = op; values["token"] = token; values["viewer"] = viewerToken()
        values["password_hash"] = password.isEmpty ? "" : DriveClient.passwordDigest(token: token, password: password)
        return try await HproseClient(endpoint: endpoint).runMApp("network_share", request: values)
    }
    func browse(_ path: String) async throws -> [NetworkEntry] {
        let result = try await call(network ? "browse" : "snapshot_browse", ["path": path])
        let entries = (result["entries"]?.listValue ?? []).map(NetworkEntry.init)
        guard entries.allSatisfy({ validLeaf($0.name) && $0.size >= 0 && $0.path.hasPrefix("/") }),
              Set(entries.map(\.path)).count == entries.count else { throw HproseError.malformedResponse }
        return entries
    }
    func nodeThumbnail(_ entry: NetworkEntry) async throws -> NodeThumbnail {
        // Direct CID links have no managed-share capability; keep their local decoder.
        guard !token.isEmpty else { return .unavailable }
        let source = ThumbnailSource(group: scope, checksContentID: false,
            send: { items in
                try await call("previews", ["items": ThumbnailBatcher.json(items)])["thumbnails"]?.listValue ?? []
            },
            single: { item in
                try NodeThumbnail.parse(try await call("preview", ["path": item.path, "version": item.contentID]))
            })
        do {
            let result = try await ThumbnailBatcher.shared.request(source, ThumbnailItem(path: entry.path, contentID: entry.version))
            try Task.checkCancellation()
            return result
        } catch let error as LifeDriveError where error.code == "lifedrive.share.invalid_path" {
            // Older nodes did not expose share previews. Other failures (expiry,
            // revocation, transport) must not turn into a full-file download.
            return .unavailable
        }
    }
    func single() async throws -> NetworkEntry {
        guard validLeaf(name) else { throw HproseError.malformedResponse }
        if network {
            let result = try await call("stat", ["path": "/"])
            return NetworkEntry(.map(["name": .string(name), "path": .string("/"), "size": result["size"] ?? .int(0),
                "version": result["version"] ?? .string(""), "folder": .bool(false)]))
        }
        guard let root else { throw HproseError.malformedResponse }
        var request = URLRequest(url: root); request.httpMethod = "HEAD"
        let (_, response) = try await NodeConnection.shared.resumingAcrossBackground { [request] in try await URLSession.shared.data(for: request) }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              let length = response.value(forHTTPHeaderField: "Content-Length"), let size = Int64(length), size >= 0 else { throw HproseError.malformedResponse }
        return NetworkEntry(.map(["name": .string(name), "path": .string("/"), "size": .int(size), "folder": .bool(false)]))
    }
    private func validLeaf(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
        !name.contains("/") && !name.contains("\\") && !name.unicodeScalars.contains(where: { $0.value < 32 })
    }
    func read(_ entry: NetworkEntry, offset: Int64, count: Int) async throws -> Data {
        try await NodeConnection.shared.resumingAcrossBackground { try await readOnce(entry, offset: offset, count: count) }
    }
    private func readOnce(_ entry: NetworkEntry, offset: Int64, count: Int) async throws -> Data {
        try Task.checkCancellation()
        guard offset >= 0, offset < entry.size, count > 0 else { throw HproseError.malformedResponse }
        let length = min(count, 4 * 1024 * 1024, Int(entry.size - offset))
        if network {
            let result = try await callOnce("read", ["path": entry.path, "version": entry.version, "offset": String(offset), "count": String(length)])
            guard result["size"]?.intValue == entry.size, let encoded = result["data"]?.stringValue,
                  let bytes = Data(base64Encoded: encoded), bytes.count == length else { throw HouseholdError(L("The file changed. Refresh the folder and download again.")) }
            return bytes
        }
        // Recheck access before each range, including after expiry or revocation.
        if !token.isEmpty { _ = try await HproseClient(endpoint: endpoint).runMApp("share_open", request: ["token": token, "viewer": viewerToken(),
            "password_hash": password.isEmpty ? "" : DriveClient.passwordDigest(token: token, password: password)]) }
        guard var url = root else { throw HproseError.malformedResponse }
        if folder { for part in entry.path.split(separator: "/") { url.appendPathComponent(String(part)) } }
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-\(offset + Int64(length) - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse,
              (response.statusCode == 206 || (response.statusCode == 200 && offset == 0 && entry.size == Int64(length))),
              data.count == length else { throw HproseError.malformedResponse }
        return data
    }
}
