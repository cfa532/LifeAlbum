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
    /// Display position: a batch is sent in this order, whatever order its
    /// cells asked in, because the node makes covers in the order asked.
    var rank = Int.max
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
///
/// One request per drive or share is in flight at a time. Each one costs about 0.3 s through
/// Leither however few covers it carries, and cells ask a few milliseconds apart, so closing
/// every batch after its 40 ms window sent a screenful as a string of three-cover requests
/// queued one behind another. A batch whose window closes while another is in flight keeps
/// collecting until that answer is back, so the rest of the screen travels as one request.
actor ThumbnailBatcher {
    static let shared = ThumbnailBatcher()
    private static let maximum = 128
    private final class Batch: @unchecked Sendable {
        var items: [ThumbnailItem] = []
        var task: Task<[HproseValue], Error>?
    }
    private var open: [String: Batch] = [:]
    private var sending: Set<String> = []
    private var turns: [String: [CheckedContinuation<Void, Never>]] = [:]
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
                await self.takeTurn(group)
                defer { self.endTurn(group) }
                self.close(group, created)
                // Display order, not the order the cells happened to ask in; the
                // stable sort keeps asking order among items of equal rank.
                let ordered = created.items.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
                let rows = try await source.send(ordered)
                // Answers come back in the order sent; give each one back by path.
                var byPath: [String: HproseValue] = [:]
                for (item, row) in zip(ordered, rows) where byPath[item.path] == nil { byPath[item.path] = row }
                return created.items.map { byPath[$0.path] ?? .null }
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

    /// Waits until no batch for this group is in flight, then marks this one as sending.
    private func takeTurn(_ group: String) async {
        if sending.insert(group).inserted { return }
        await withCheckedContinuation { turns[group, default: []].append($0) }
    }

    /// Hands the group to the next waiting batch, in the order they waited.
    private func endTurn(_ group: String) {
        guard var waiting = turns[group], !waiting.isEmpty else { sending.remove(group); return }
        let next = waiting.removeFirst()
        turns[group] = waiting.isEmpty ? nil : waiting
        next.resume()
    }

    static func json(_ items: [ThumbnailItem]) -> String {
        let rows = items.map { ["path": $0.path, "content_id": $0.contentID, "version": $0.contentID] }
        return (try? JSONSerialization.data(withJSONObject: rows)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}
