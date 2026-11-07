import Foundation

/// The node's thumbnail answer, one shape for personal (IPFS) files and shared
/// drives, photos and videos alike. The node makes it once, on first view, from
/// bounded ranges of the original, and keeps it; the phone never downloads a
/// whole file for a cover while the node can make one.
enum NodeThumbnail: Sendable {
    case ready(Data)
    /// The node is making it. Ask again after this many seconds.
    case pending(retryAfter: TimeInterval)
    /// The node cannot make this one. Browsing keeps an icon and never downloads an original.
    case unavailable

    /// Reads a `video_poster` or `network.preview` reply; both carry `status`, `bytes` and `media_type`.
    static func parse(_ reply: [String: HproseValue], contentID: String? = nil) throws -> NodeThumbnail {
        switch reply["status"]?.stringValue {
        case "ready": break
        // The node paces cover completion, so a pending re-ask after one second
        // renders each cover as it finishes instead of in clumps.
        case "pending": return .pending(retryAfter: min(300, max(1, Double(reply["retry_after"]?.intValue ?? 1))))
        default: return .unavailable
        }
        if let contentID, reply["content_id"]?.stringValue != contentID {
            throw HouseholdError(L("This file’s contents have changed."))
        }
        let data: Data?
        if case .bytes(let bytes) = reply["bytes"] { data = bytes }
        else { data = reply["bytes"]?.stringValue.flatMap { Data(base64Encoded: $0) } }
        guard let data, !data.isEmpty, data.count <= 128 * 1024 else {
            throw HouseholdError(L("The node returned an invalid thumbnail."))
        }
        return .ready(data)
    }
}

/// One file a cover is wanted for. A share's file version travels as `contentID`.
struct ThumbnailItem: Sendable {
    let path: String
    let contentID: String
}

/// How to ask the node for covers of one drive or share, shared by personal files and shared
/// drives: `send` carries several files in one request and returns its rows in order, and
/// `single` is the one-file request an older node still answers.
struct ThumbnailSource: Sendable {
    let group: String
    let checksContentID: Bool
    let send: @Sendable ([ThumbnailItem]) async throws -> [HproseValue]
    let single: @Sendable (ThumbnailItem) async throws -> NodeThumbnail
}

/// Every request from the phone passes through the node's interpreter one at a time, so covers
/// asked for within a few milliseconds travel together as one request — a visible window plus
/// one screen ahead — for one drive or share, and come back in the order asked.
actor ThumbnailBatcher {
    static let shared = ThumbnailBatcher()
    private static let maximum = 128
    private final class Batch: @unchecked Sendable {
        var items: [ThumbnailItem] = []
        var task: Task<[HproseValue], Error>?
    }
    private var open: [String: Batch] = [:]
    private var legacy = false

    func request(_ source: ThumbnailSource, _ item: ThumbnailItem) async throws -> NodeThumbnail {
        if legacy { return try await source.single(item) }
        let batch: Batch
        if let current = open[source.group], current.items.count < Self.maximum { batch = current }
        else {
            let created = Batch()
            open[source.group] = created
            created.task = Task { [group = source.group] in
                try await Task.sleep(for: .milliseconds(40))
                self.close(group, created)
                return try await source.send(created.items)
            }
            batch = created
        }
        let index = batch.items.count
        batch.items.append(item)
        // A full batch goes now; a request after it starts the next one.
        if batch.items.count == Self.maximum { close(source.group, batch) }
        do {
            let rows = try await batch.task!.value
            guard index < rows.count, let row = rows[index].mapValue, row["path"]?.stringValue == item.path else { return .unavailable }
            return try NodeThumbnail.parse(row, contentID: source.checksContentID ? item.contentID : nil)
        } catch let failure where failure.localizedDescription.contains("is not available in household mode") {
            // A node without batching: ask for each file on its own.
            legacy = true
            return try await source.single(item)
        }
    }

    private func close(_ group: String, _ batch: Batch) { if open[group] === batch { open[group] = nil } }

    static func json(_ items: [ThumbnailItem]) -> String {
        let rows = items.map { ["path": $0.path, "content_id": $0.contentID, "version": $0.contentID] }
        return (try? JSONSerialization.data(withJSONObject: rows)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}
