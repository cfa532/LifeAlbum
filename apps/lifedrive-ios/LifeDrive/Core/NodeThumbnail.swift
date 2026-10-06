import Foundation

/// The node's thumbnail answer, one shape for personal (IPFS) files and shared
/// drives, photos and videos alike. The node makes it once, on first view, from
/// bounded ranges of the original, and keeps it; the phone never downloads a
/// whole file for a cover while the node can make one.
enum NodeThumbnail: Sendable {
    case ready(Data)
    /// The node is making it. Ask again after this many seconds.
    case pending(retryAfter: TimeInterval)
    /// The node cannot make this one (format, no FFmpeg, backing off): use the phone's own decoder.
    case unavailable

    /// Reads a `video_poster` or `network.preview` reply; both carry `status`, `bytes` and `media_type`.
    static func parse(_ reply: [String: HproseValue], contentID: String? = nil) throws -> NodeThumbnail {
        switch reply["status"]?.stringValue {
        case "ready": break
        case "pending": return .pending(retryAfter: min(300, max(3, Double(reply["retry_after"]?.intValue ?? 3))))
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
