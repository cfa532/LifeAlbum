import Foundation

/// The first few lines of a text file, for the card that stands in for it.
///
/// A photograph shows itself and a document does not, so every text file in a
/// folder looked identical: the same grey page icon, distinguishable only by
/// name. The head of the file is the cheapest thing that tells them apart, and
/// it is genuinely cheap -- Leither serves `/mm/` with byte ranges, so this asks
/// for two kilobytes and stops, whatever the file's size.
///
/// Cached by content id like everything else, so a folder redraws from disk.
actor TextPeek {
    static let shared = TextPeek()

    /// Enough for a handful of lines at card size, and small enough that a
    /// hundred of them cost nothing.
    private static let headBytes = 2048
    private static let lines = 6

    private var kept: [String: String] = [:]
    private var failed: Set<String> = []
    private var generation = 0

    func clear() throws {
        generation += 1
        kept.removeAll()
        failed.removeAll()
        if FileManager.default.fileExists(atPath: diskRoot.path) {
            try FileManager.default.removeItem(at: diskRoot)
        }
        try FileManager.default.createDirectory(at: diskRoot, withIntermediateDirectories: true)
    }

    private let diskRoot: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = base.appendingPathComponent("lifedrive-peeks", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()

    /// Whether this object is the sort of thing that has readable text in it.
    ///
    /// The node names `text/plain` and `application/json`, and everything else
    /// it does not recognise arrives as `application/octet-stream` -- so a .md
    /// or .csv would be missed on media type alone.
    nonisolated static func reads(_ object: DriveObject) -> Bool {
        guard !object.isFolder, object.kind == "file" else { return false }
        if object.mediaType.hasPrefix("text/") || object.mediaType == "application/json" { return true }
        let extensions = ["txt", "md", "markdown", "csv", "tsv", "log", "json", "xml", "yml", "yaml", "ini", "conf"]
        return extensions.contains((object.displayName as NSString).pathExtension.lowercased())
    }

    func snippet(for object: DriveObject, at url: URL, nodeID: String) async -> String? {
        let expectedGeneration = generation
        let key = HouseholdStore.cacheKey(object.storageKey)
        let file = diskRoot.appendingPathComponent(key)
        if CacheRetention.expired(file) {
            kept[key] = nil
            try? FileManager.default.removeItem(at: file)
        }
        if let kept = kept[key] { CacheRetention.touch(file); return kept }
        if failed.contains(key) { return nil }
        if let stored = try? String(contentsOf: diskRoot.appendingPathComponent(key), encoding: .utf8) {
            kept[key] = stored
            CacheRetention.touch(file)
            return stored
        }

        let head = await head(of: url, object: object, nodeID: nodeID)
        guard expectedGeneration == generation, !Task.isCancelled else { return nil }
        guard let head, let text = Self.opening(of: head) else {
            failed.insert(key)
            return nil
        }
        kept[key] = text
        try? text.write(to: diskRoot.appendingPathComponent(key), atomically: true, encoding: .utf8)
        Task { await MediaCachePolicy.shared.wrote(Int64(text.utf8.count)) }
        return text
    }

    /// The first bytes, however the file is reachable. A cached copy is already
    /// on this phone, and a Range header means nothing to a file URL.
    private func head(of url: URL, object: DriveObject, nodeID: String) async -> Data? {
        let content = DownloadedContentCache.shared
        let key = DownloadedContentCache.Key.file(object)
        let expected = await content.generation
        let lease = await content.lease(key)
        defer { withExtendedLifetime(lease) {} }
        if let cached = await content.read(key, offset: 0, count: Self.headBytes) { return cached }
        if url.isFileURL {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            return try? handle.read(upToCount: Self.headBytes)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 15
        request.setValue("bytes=0-\(Self.headBytes - 1)", forHTTPHeaderField: "Range")
        let readRequest = request
        guard let (data, response) = try? await NodeEndpoint.of(nodeID).read(url, action: { address in
            var request = readRequest
            request.url = address
            return try await HouseholdStore.transport(for: address).data(for: request)
        }) else { return nil }
        guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode),
              key.scope == HouseholdStore.cacheKey("media"), !Task.isCancelled else { return nil }
        await content.write(data, key: key, offset: 0, generation: expected)
        return data.prefix(Self.headBytes)
    }

    /// Readable opening lines, or nothing at all.
    ///
    /// Two kilobytes of a text file end mid-character often enough that strict
    /// UTF-8 decoding would drop perfectly good files, so the tail is trimmed
    /// back until it decodes. A file that still will not decode is binary
    /// whatever its extension claimed, and gets its icon back.
    private static func opening(of head: Data) -> String? {
        var candidate = head
        var text: String?
        for _ in 0..<4 {
            if let decoded = String(data: candidate, encoding: .utf8) { text = decoded; break }
            guard !candidate.isEmpty else { break }
            candidate = candidate.dropLast()
        }
        guard let text else { return nil }
        let opening = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(lines)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return opening.isEmpty ? nil : opening
    }
}
